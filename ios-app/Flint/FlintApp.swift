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
            if !onboarded && auth.status != .approved {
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
            appLock.transition(to: .active)
            auth.refresh()
            reconcile(.foreground)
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
    /// The PIN never blocks the pass or recovery route (ADR-012 §7, PC-50).
    @State private var showRecovery = false
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        ZStack {
            FlintGroundBackground()
            // Scrolls at accessibility sizes so the PIN field and Unlock stay reachable.
            GeometryReader { geometry in
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(spacing: 14) {
                        FlintMark(size: 40)
                        Text("Flint").font(FlintFont.text(44, weight: .bold, relativeTo: .largeTitle)).tracking(-1).foregroundStyle(FlintBrand.bone)
                            .accessibilityAddTraits(.isHeader)
                        Text("Enter PIN").flintSecondary(15)
                        SecureField("PIN", text: $pin)
                            .keyboardType(.numberPad)
                            .font(FlintFont.display(28))
                            .multilineTextAlignment(.center)
                            .foregroundStyle(FlintBrand.bone)
                            .frame(minWidth: 180, maxWidth: typeSize.isAccessibilitySize ? 280 : 180, minHeight: 52)
                            .fixedSize(horizontal: false, vertical: true)
                            .overlay(alignment: .bottom) { FlintHairline(opacity: 0.25) }
                        if showError {
                            Text("Incorrect PIN").font(FlintFont.text(13)).foregroundStyle(FlintBrand.danger)
                        }
                        Spacer(minLength: 24)
                        Button("Unlock") {
                            if !lock.unlock(with: pin) {
                                showError = true
                                pin = ""
                                // The error appears without moving focus; say it after the field's
                                // own value-change announcement so it isn't clipped.
                                DispatchQueue.main.async {
                                    UIAccessibility.post(notification: .announcement,
                                                         argument: String(localized: "Incorrect PIN"))
                                }
                            }
                        }
                        .buttonStyle(EmberButtonStyle())
                        Button("Emergency Pass & recovery") {
                            // Drop the PIN keypad so it can't cover the pass controls.
                            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder),
                                                            to: nil, from: nil, for: nil)
                            showRecovery = true
                        }
                            .buttonStyle(QuietButtonStyle(color: FlintBrand.mist))
                            .accessibilityHint("Use the Emergency Pass or see how to lift blocks without the PIN")
                    }
                    .padding(.top, typeSize.isAccessibilitySize ? 40 : 96)
                    .padding(.horizontal, 24)
                    .padding(.bottom, 12)
                    .frame(minHeight: geometry.size.height)
                }
            }
        }
        // In place, not a presented cover: the gate's privacy curtain must stay above it, and a
        // re-lock that swaps the gate out discards it.
        .accessibilityHidden(showRecovery)
        .overlay {
            if showRecovery {
                LockedRecoveryView { showRecovery = false }
            }
        }
    }
}
