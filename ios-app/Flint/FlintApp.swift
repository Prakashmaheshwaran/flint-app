import SwiftUI
import UIKit
import FlintCore

@main
struct FlintApp: App {
    @AppStorage(FlintAppearancePreference.storageKey)
    private var appearanceRaw = FlintAppearancePreference.dark.rawValue

    init() {
        FlintFont.registerAll()
        FlintAppearance.apply()
    }

    private var appearance: FlintAppearancePreference {
        FlintAppearancePreference(rawValue: appearanceRaw) ?? .dark
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .preferredColorScheme(appearance.colorScheme)
        }
    }
}

/// Top-level shell: an optional app-PIN gate, first-run onboarding, then the four tabs in a
/// floating bar backed by an opaque ground tray and top fade. A running session (and its Complete
/// screen) covers every tab.
struct RootView: View {
    @StateObject private var appLock = FlintAppLock()
    @AppStorage("flint.onboarded") private var onboarded = false
    @AppStorage(FlintAppearancePreference.storageKey)
    private var appearanceRaw = FlintAppearancePreference.dark.rawValue
    @StateObject private var auth = AuthorizationModel()
    @StateObject private var session = SessionViewModel()
    @State private var tab: FlintTab = .today
    @State private var showStart = false
    @State private var openEmergencyPassOnYou = false
    @State private var tabBarHeight: CGFloat?
    @Environment(\.scenePhase) private var scenePhase

    private var appearance: FlintAppearancePreference {
        FlintAppearancePreference(rawValue: appearanceRaw) ?? .dark
    }

    var body: some View {
        Group {
            if !onboarded && !auth.isApproved {
                OnboardingView(auth: auth) { onboarded = true }
            } else {
                tabs
            }
        }
        // Keep the initial frame private while the scene window attaches. Retain the
        // hierarchy so active sessions and in-progress navigation survive re-locking.
        .opacity(appLock.state.isProtected ? 0 : 1)
        .allowsHitTesting(!appLock.state.isProtected)
        .accessibilityHidden(appLock.state.isProtected)
        .environmentObject(appLock)
        .background(AppLockWindow(lock: appLock))
        .onAppear { updateScenePhase(scenePhase) }
        .onChange(of: scenePhase, perform: updateScenePhase)
        .modifier(FlintGlanceObservation())
        .onChange(of: auth.status) { _ in reconcile(.configEdit) }
        .task { await FlintProtectionReconciler.shared.reconcile(trigger: .launch) }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.significantTimeChangeNotification)) { _ in
            reconcile(.significantTimeChange)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSNotification.Name.NSSystemTimeZoneDidChange)) { _ in
            reconcile(.timeZoneChange)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSNotification.Name.NSSystemClockDidChange)) { _ in
            reconcile(.significantTimeChange)
        }
        .onReceive(NotificationCenter.default.publisher(for: .flintProtectionConfigurationChanged)) { _ in
            reconcile(.configEdit)
        }
        .onReceive(NotificationCenter.default.publisher(for: .flintOpenEmergencyPass)) { _ in
            showStart = false
            openEmergencyPassOnYou = true
            tab = .you
        }
    }

    private func reconcile(_ trigger: FlintProtectionTrigger) {
        Task { await FlintProtectionReconciler.shared.reconcile(trigger: trigger) }
    }

    private func updateScenePhase(_ phase: ScenePhase) {
        // SwiftUI owns this scene and can finish activation after the UIKit window
        // anchor attaches. Reconcile here as well as in the synchronous privacy hooks.
        switch phase {
        case .active:
            // Cross-check SwiftUI `.active` against UIKit's authoritative scene state so
            // a coalesced/late `.active` never drops the privacy curtain after deactivation
            // or backgrounding (L2).
            let observed = AppLockSceneState.phase ?? .inactive
            appLock.transition(to: .active, ifSceneIs: observed)
            if observed == .active {
                auth.refresh()
                reconcile(.foreground)
            }
        case .inactive: appLock.transition(to: .inactive)
        case .background:
            // SwiftUI can deliver this late, after the scene has reactivated. The live
            // activation state is authoritative; adopting a stale background would
            // strand the gate on a blank, non-interactive screen.
            appLock.transition(to: .background, ifSceneIs: AppLockSceneState.phase ?? .background)
        @unknown default: appLock.transition(to: .inactive)
        }
    }

    private var tabs: some View {
        VStack(spacing: 0) {
            Group {
                switch tab {
                case .today: TodayView(auth: auth, vm: session, showStart: $showStart,
                                       onOpenRules: { tab = .rules })
                case .rules: RulesView(auth: auth)
                case .insights: StatsView(auth: auth)
                case .you: SettingsView(openEmergencyPass: $openEmergencyPassOnYou)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()
            .overlay(alignment: .bottom) {
                LinearGradient(
                    colors: [FlintBrand.ground.opacity(0), FlintBrand.ground],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .frame(height: 24)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
            .environment(\.flintTabBarHeight, tabBarHeight)
            .environment(\.flintTabBarDocked, true)

            // Docked floating bar beneath the clipped tab container so scrolled rows never sit
            // behind the bar or falsely intercept taps/VoiceOver focus, while the 24pt gradient
            // above softens scrolling content into the opaque ground tray.
            FlintTabBar(selection: $tab, includesFade: false)
                .background(GeometryReader { proxy in
                    Color.clear.preference(key: FlintTabBarHeightPreference.self, value: proxy.size.height)
                })
        }
        .onPreferenceChange(FlintTabBarHeightPreference.self) { tabBarHeight = $0 }
        .background {
            ZStack(alignment: .top) {
                FlintBrand.ground
                if tab == .insights { InsightsBackdrop() }
            }
            .ignoresSafeArea()
        }
        .ignoresSafeArea(.keyboard)
        .fullScreenCover(isPresented: Binding(get: { session.active != nil }, set: { _ in })) {
            SessionView(vm: session, auth: auth)
                .preferredColorScheme(appearance.colorScheme)
        }
        .fullScreenCover(item: Binding(
            get: { session.finished.map(FinishedItem.init) },
            set: { if $0 == nil { session.finished = nil } }
        )) { item in
            SessionCompleteView(finished: item.value, onDone: { session.finished = nil }, onAgain: {
                session.finished = nil
                tab = .today
                showStart = true
            })
            .preferredColorScheme(appearance.colorScheme)
        }
    }
}

private struct FinishedItem: Identifiable {
    let value: SessionViewModel.Finished
    var id: String { "\(value.name)-\(value.minutes)" }
}

struct PINGateView: View {
    @ObservedObject var lock: FlintAppLock
    @State private var pin = ""
    @State private var showError = false
    @State private var retryFailed = false
    @State private var countdownTick: UInt = 0
    @State private var announcementTracker = FlintPINAnnouncementTracker()
    /// The PIN never blocks the pass or recovery route (ADR-012 §7, PC-50).
    @State private var showRecovery = false
    @FocusState private var pinFocused: Bool
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var shouldTickCountdown: Bool {
        lock.state.pinStatus == .set
            && lock.state.phase == .active
            && lock.state.lockoutCooldownSeconds > 0
    }

    var body: some View {
        let remaining = currentRemainingLockout(tick: countdownTick)
        NavigationStack {
            ZStack {
                FlintGroundBackground()
                gateScrollView(remaining: remaining)
                    .background {
                        PINLockoutCountdownTicker(
                            active: shouldTickCountdown,
                            onTick: {
                                countdownTick &+= 1
                                handleCountdownTick()
                            }
                        )
                    }
            }
            .toolbar(.hidden, for: .navigationBar)
            .toolbar {
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Done") { dismissKeypad() }
                }
            }
        }
        .onAppear {
            lock.reconcileLockout()
            let currentRemaining = lock.remainingLockout()
            announcementTracker.sync(remaining: currentRemaining)
            if FlintPINLockoutFormatting.wholeSeconds(remaining: currentRemaining) > 0
                || lock.state.pinStatus == .unavailable {
                dismissKeypad()
            }
        }
        .onChange(of: lock.state.phase) { phase in
            if phase == .active {
                handlePhaseActivated()
            }
        }
        .onChange(of: pin) { newValue in
            if !newValue.isEmpty { showError = false }
        }
        .onChange(of: lock.state.pinStatus) { status in
            if status == .unavailable {
                pin = ""
                showError = false
                announcementTracker.reset()
                dismissKeypad()
            } else {
                retryFailed = false
            }
        }
        .onDisappear {
            pin = ""
            showError = false
            pinFocused = false
        }
        // In place, not a presented cover: the gate's privacy curtain must stay above it, and a
        // re-lock that swaps the gate out discards it.
        .accessibilityHidden(showRecovery)
        .overlay {
            if showRecovery {
                LockedRecoveryView { showRecovery = false }
            }
        }
        .onChange(of: showRecovery) { _ in
            DispatchQueue.main.async {
                UIAccessibility.post(notification: .screenChanged, argument: nil)
            }
        }
    }

    private func currentRemainingLockout(tick _: UInt) -> TimeInterval {
        lock.remainingLockout()
    }

    private func gateScrollView(remaining: TimeInterval) -> some View {
        let isLockedOut = FlintPINLockoutFormatting.wholeSeconds(remaining: remaining) > 0
        return GeometryReader { geometry in
            ScrollViewReader { proxy in
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(spacing: 14) {
                        FlintMark(size: 40)
                            .accessibilityHidden(true)
                        Text("Flint")
                            .font(FlintFont.text(44, weight: .bold, relativeTo: .largeTitle))
                            .tracking(-1)
                            .foregroundStyle(FlintBrand.bone)
                            .accessibilityAddTraits(.isHeader)

                        if lock.state.pinStatus == .unavailable {
                            unavailableContent
                        } else {
                            pinEntryContent(remaining: remaining, isLockedOut: isLockedOut)
                        }

                        Spacer(minLength: 24)

                        if lock.state.pinStatus == .unavailable {
                            Button("Check again", action: checkAgain)
                                .buttonStyle(EmberButtonStyle())
                                .accessibilityIdentifier("pin.gate.retry")
                        } else {
                            Button("Unlock", action: submitPIN)
                                .buttonStyle(EmberButtonStyle())
                                .disabled(pin.isEmpty || isLockedOut)
                                .accessibilityHint(PINActionAccessibilityHints.unlockHint(
                                    pinEmpty: pin.isEmpty,
                                    isLockedOut: isLockedOut,
                                    remaining: remaining
                                ))
                                .accessibilityIdentifier("pin.gate.unlock")
                        }

                        Button("Emergency Pass & recovery") {
                            dismissKeypad()
                            showRecovery = true
                        }
                        .buttonStyle(QuietButtonStyle(color: FlintBrand.mist))
                        .accessibilityHint("Use the Emergency Pass or see how to lift blocks without the PIN")
                        .accessibilityIdentifier("pin.gate.recovery")
                    }
                    .padding(.top, typeSize.isAccessibilitySize ? 24 : 72)
                    .padding(.horizontal, 24)
                    .padding(.bottom, 12)
                    .frame(minHeight: geometry.size.height)
                }
                .scrollBounceBehaviorBasedOnSizeIfAvailable()
                .onChange(of: isLockedOut) { lockedOut in
                    guard lockedOut else { return }
                    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) {
                        proxy.scrollTo("pin.gate.lockout", anchor: .center)
                    }
                }
            }
        }
    }

    private var unavailableContent: some View {
        FlintCard(radius: 20, padding: EdgeInsets(top: 16, leading: 16, bottom: 16, trailing: 16)) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(FlintBrand.emberText)
                    .accessibilityHidden(true)
                Text("App Lock unavailable")
                    .font(FlintFont.text(17, weight: .semibold, relativeTo: .headline))
                    .foregroundStyle(FlintBrand.bone)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
            }
            Text("Flint couldn’t verify your saved PIN right now, so the app stays locked. Check again, or use Emergency Pass & recovery below.")
                .font(FlintFont.text(15))
                .foregroundStyle(FlintBrand.mist)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 6)
            if retryFailed {
                Text("Still couldn’t check your PIN. Try again in a moment, or use Emergency Pass & recovery.")
                    .font(FlintFont.text(14, weight: .medium, relativeTo: .footnote))
                    .foregroundStyle(FlintBrand.danger)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 8)
                    .accessibilityIdentifier("pin.gate.retryFailed")
            }
        }
        .accessibilityIdentifier("pin.gate.unavailableCard")
    }

    @ViewBuilder
    private func pinEntryContent(remaining: TimeInterval, isLockedOut: Bool) -> some View {
        Text("Enter PIN")
            .flintSecondary(15)
            .fixedSize(horizontal: false, vertical: true)

        SecureField("PIN", text: $pin)
            .keyboardType(.numberPad)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .font(FlintFont.text(22))
            .multilineTextAlignment(.center)
            .foregroundStyle(FlintBrand.bone)
            .padding(14)
            .frame(minWidth: 180, maxWidth: typeSize.isAccessibilitySize ? .infinity : 220, minHeight: 52)
            .fixedSize(horizontal: false, vertical: true)
            .background(RoundedRectangle(cornerRadius: 12).fill(FlintBrand.card))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(FlintBrand.controlBorder))
            .focused($pinFocused)
            .disabled(isLockedOut)
            .opacity(isLockedOut ? 0.5 : 1)
            .accessibilityHint(isLockedOut ? "Disabled during wait" : "")
            .accessibilityIdentifier("pin.gate.input")

        if isLockedOut {
            lockoutStatusBlock(remaining: remaining)
                .id("pin.gate.lockout")
        } else if showError {
            Text(FlintPINLockoutFormatting.wrongPINMessage(attemptsBeforeLockout: lock.state.attemptsBeforeLockout))
                .font(FlintFont.text(14, weight: .medium, relativeTo: .footnote))
                .foregroundStyle(FlintBrand.danger)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("pin.gate.error")
        }
    }

    private func lockoutStatusBlock(remaining: TimeInterval) -> some View {
        FlintCard(radius: 20, padding: EdgeInsets(top: 14, leading: 16, bottom: 14, trailing: 16)) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Too many wrong PIN tries")
                    .font(FlintFont.text(15, weight: .semibold, relativeTo: .headline))
                    .foregroundStyle(FlintBrand.danger)
                    .fixedSize(horizontal: false, vertical: true)
                Text(FlintPINLockoutFormatting.visualCountdown(remaining: remaining))
                    .font(FlintFont.text(15, weight: .medium, relativeTo: .subheadline).monospacedDigit())
                    .foregroundStyle(FlintBrand.bone)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel(FlintPINLockoutFormatting.spokenCountdown(remaining: remaining))
                if lock.state.lockoutReanchoredAfterReboot {
                    Text("The wait restarted after your iPhone restarted.")
                        .font(FlintFont.text(13))
                        .foregroundStyle(FlintBrand.mist)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Text("Emergency Pass & recovery is still available below.")
                    .font(FlintFont.text(13))
                    .foregroundStyle(FlintBrand.mist)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityIdentifier("pin.gate.lockoutCard")
    }

    private func submitPIN() {
        guard !pin.isEmpty else { return }
        let outcome = lock.unlockResult(with: pin)
        pin = ""
        switch outcome {
        case .succeeded:
            showError = false
            announcementTracker.reset()
        case .unavailable:
            showError = false
            retryFailed = false
            announcementTracker.reset()
            dismissKeypad()
            DispatchQueue.main.async {
                UIAccessibility.post(notification: .screenChanged,
                                     argument: String(localized: "App Lock unavailable"))
            }
        case .lockedOut:
            showError = false
            dismissKeypad()
            let announcement = announcementTracker.onFailedAttempt(
                remaining: lock.remainingLockout(),
                attemptsBeforeLockout: lock.state.attemptsBeforeLockout,
                includesRecoveryHint: true
            )
            // The error appears without moving focus; say it after the field's
            // own value-change announcement so it isn't clipped.
            DispatchQueue.main.async {
                UIAccessibility.post(notification: .announcement, argument: announcement)
            }
        case .wrongPIN:
            showError = true
            let announcement = announcementTracker.onFailedAttempt(
                remaining: 0,
                attemptsBeforeLockout: lock.state.attemptsBeforeLockout,
                includesRecoveryHint: true
            )
            DispatchQueue.main.async {
                UIAccessibility.post(notification: .announcement, argument: announcement)
            }
        case .storageWriteFailed, .rejected:
            showError = false
        }
    }

    private func checkAgain() {
        lock.refresh()
        switch lock.state.pinStatus {
        case .unavailable:
            retryFailed = true
            DispatchQueue.main.async {
                UIAccessibility.post(notification: .announcement,
                                     argument: String(localized: "Still couldn’t check your PIN."))
            }
        case .set:
            retryFailed = false
            let remaining = lock.remainingLockout()
            announcementTracker.sync(remaining: remaining)
            if FlintPINLockoutFormatting.wholeSeconds(remaining: remaining) > 0 {
                dismissKeypad()
                let announcement = FlintPINLockoutFormatting.lockoutEnteredAnnouncement(
                    remaining: remaining,
                    includesRecoveryHint: true
                )
                DispatchQueue.main.async {
                    UIAccessibility.post(notification: .announcement, argument: announcement)
                }
            } else {
                DispatchQueue.main.async {
                    UIAccessibility.post(notification: .announcement,
                                         argument: String(localized: "Enter PIN"))
                }
            }
        case .notSet:
            retryFailed = false
            announcementTracker.reset()
        }
    }

    private func handlePhaseActivated() {
        guard lock.state.pinStatus == .set else {
            announcementTracker.reset()
            return
        }
        lock.reconcileLockout()
        countdownTick &+= 1
        handleCountdownTick()
    }

    private func handleCountdownTick() {
        guard lock.state.pinStatus == .set else {
            announcementTracker.reset()
            return
        }
        let wholeSeconds = FlintPINLockoutFormatting.wholeSeconds(remaining: lock.remainingLockout())
        if wholeSeconds == 0, lock.state.lockoutCooldownSeconds > 0 {
            lock.reconcileLockout()
        }
        if let announcement = announcementTracker.onTick(
            remaining: TimeInterval(wholeSeconds),
            includesRecoveryHint: true
        ), !showRecovery {
            DispatchQueue.main.async {
                UIAccessibility.post(notification: .announcement, argument: announcement)
            }
        }
    }

    private func dismissKeypad() {
        pinFocused = false
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder),
                                        to: nil, from: nil, for: nil)
    }
}

private extension View {
    @ViewBuilder func scrollBounceBehaviorBasedOnSizeIfAvailable() -> some View {
        if #available(iOS 16.4, *) {
            scrollBounceBehavior(.basedOnSize)
        } else {
            self
        }
    }
}
