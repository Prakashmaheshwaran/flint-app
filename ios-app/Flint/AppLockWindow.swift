import Combine
import SwiftUI
import UIKit
import FlintCore

extension FlintAppLock.Phase {
    /// The lock phase implied by UIKit's authoritative scene activation state.
    init(sceneActivationState: UIScene.ActivationState) {
        switch sceneActivationState {
        case .foregroundActive: self = .active
        case .background: self = .background
        case .foregroundInactive, .unattached: self = .inactive
        @unknown default: self = .inactive
        }
    }
}

/// Live activation state of the scene hosting the app. SwiftUI can deliver coalesced
/// `.background` or `.active` reports out of order with UIKit; this is the authority used
/// to reject stale reports and keep the privacy curtain and gate state accurate (L2).
@MainActor
enum AppLockSceneState {
    weak static var attachedScene: UIWindowScene?

    static var phase: FlintAppLock.Phase? {
        if let attachedScene {
            return FlintAppLock.Phase(sceneActivationState: attachedScene.activationState)
        }
        let states = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .map(\.activationState)
        return phase(for: states)
    }

    static func phase(for states: [UIScene.ActivationState]) -> FlintAppLock.Phase? {
        guard !states.isEmpty else { return nil }
        if states.contains(.foregroundActive) { return .active }
        if states.contains(.foregroundInactive) { return .inactive }
        if states.contains(.background) { return .background }
        return .inactive
    }
}

/// A separate scene window keeps the gate above navigation, sheets, alerts and session
/// covers. A root SwiftUI overlay alone would sit *under* those presentations.
struct AppLockWindow: UIViewRepresentable {
    let lock: FlintAppLock

    func makeCoordinator() -> Coordinator { Coordinator(lock: lock) }

    func makeUIView(context: Context) -> WindowAnchor {
        let view = WindowAnchor()
        view.didAttach = { [weak coordinator = context.coordinator] window in
            coordinator?.attach(to: window)
        }
        return view
    }

    func updateUIView(_ uiView: WindowAnchor, context: Context) {
        context.coordinator.syncAppearance()
    }

    static func dismantleUIView(_ uiView: WindowAnchor, coordinator: Coordinator) {
        coordinator.detach()
    }

    final class WindowAnchor: UIView {
        var didAttach: ((UIWindow) -> Void)?
        override func didMoveToWindow() {
            super.didMoveToWindow()
            if let window { didAttach?(window) }
        }
    }

    /// UIKit owns both siblings. SwiftUI can replace its internal subviews without
    /// moving the privacy cover underneath a PIN field or exposing it to VoiceOver.
    @MainActor
    final class GateContainer: UIViewController {
        private let content: UIViewController
        let curtain = UIView()

        init(content: UIViewController) {
            self.content = content
            super.init(nibName: nil, bundle: nil)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("Use init(content:)") }

        override func viewDidLoad() {
            super.viewDidLoad()
            view.backgroundColor = FlintBrand.groundUI
            addChild(content)
            content.view.frame = view.bounds
            content.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            view.addSubview(content.view)
            content.didMove(toParent: self)

            curtain.frame = view.bounds
            curtain.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            curtain.backgroundColor = FlintBrand.groundUI
            curtain.isAccessibilityElement = true
            curtain.accessibilityViewIsModal = true
            curtain.accessibilityLabel = String(localized: "Flint is hidden")
            view.addSubview(curtain)
            cover(true)
        }

        func cover(_ visible: Bool) {
            loadViewIfNeeded()
            if visible { view.bringSubviewToFront(curtain) }
            curtain.isHidden = !visible
            content.view.accessibilityElementsHidden = visible
            content.view.isUserInteractionEnabled = !visible
        }

        override var childForStatusBarStyle: UIViewController? { content }
        override var childForStatusBarHidden: UIViewController? { content }
    }

    @MainActor
    final class Coordinator {
        private let lock: FlintAppLock
        private weak var sourceWindow: UIWindow?
        private var gateWindow: UIWindow?
        private var awaitingFirstPhase = false
        private var observation: AnyCancellable?
        private var notifications: [NSObjectProtocol] = []

        init(lock: FlintAppLock) { self.lock = lock }

        func syncAppearance() {
            let style: UIUserInterfaceStyle
            switch FlintAppearancePreference.current() {
            case .dark: style = .dark
            case .light: style = .light
            case .system: style = .unspecified
            }
            gateWindow?.overrideUserInterfaceStyle = style
        }

        func attach(to source: UIWindow) {
            guard sourceWindow !== source, let scene = source.windowScene else { return }
            detach()
            sourceWindow = source
            AppLockSceneState.attachedScene = scene
            let window = UIWindow(windowScene: scene)
            window.windowLevel = .alert + 1
            window.backgroundColor = FlintBrand.groundUI
            window.accessibilityViewIsModal = true
            let host = UIHostingController(rootView: GateContent(lock: lock))
            window.rootViewController = GateContainer(content: host)
            gateWindow = window
            syncAppearance()

            observe(UIScene.willDeactivateNotification, scene: scene, phase: .inactive)
            observe(UIScene.didEnterBackgroundNotification, scene: scene, phase: .background)
            observe(UIScene.willEnterForegroundNotification, scene: scene, phase: .inactive)
            observe(UIScene.didActivateNotification, scene: scene, phase: .active)
            // didMoveToWindow runs inside a SwiftUI update. Obscure a protected first
            // frame immediately, then publish only the current scene after that update.
            // Real scene notifications below still cover and re-lock synchronously.
            awaitingFirstPhase = true
            render(lock.state)
            DispatchQueue.main.async { [weak self, weak window] in
                guard let self, let window, self.gateWindow === window, let scene = window.windowScene,
                      self.awaitingFirstPhase else { return }
                self.awaitingFirstPhase = false
                let observed = FlintAppLock.Phase(sceneActivationState: scene.activationState)
                self.lock.transition(to: observed, ifSceneIs: observed)
                self.render(self.lock.state)
            }
            // @Published emits before storage changes. Window/key/keyboard operations can
            // synchronously trigger lifecycle callbacks, so never run them in that willSet.
            // Read the latest committed state when delivered, not a queued stale phase.
            observation = lock.$state.receive(on: DispatchQueue.main).sink { [weak self] _ in
                guard let self else { return }
                self.render(self.lock.state)
            }
        }

        private func observe(_ name: Notification.Name, scene: UIScene, phase: FlintAppLock.Phase) {
            notifications.append(NotificationCenter.default.addObserver(
                forName: name, object: scene, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.gateWindow?.windowScene === scene else { return }
                    self.awaitingFirstPhase = false
                    let observed = FlintAppLock.Phase(sceneActivationState: scene.activationState)
                    self.lock.transition(to: phase, ifSceneIs: observed)
                    self.render(self.lock.state)
                }
            })
        }

        private func render(_ state: FlintAppLock.State) {
            guard let window = gateWindow, let source = sourceWindow else { return }
            syncAppearance()
            let covered = awaitingFirstPhase || state.phase != .active
            let requiresProtection = state.pinIsSet || state.pinStatus == .unavailable
            let protected = state.isProtected || (requiresProtection && covered)
            source.accessibilityElementsHidden = protected
            source.isUserInteractionEnabled = !protected
            (window.rootViewController as? GateContainer)?.cover(covered)
            if protected {
                if window.isHidden { source.endEditing(true) }
                window.isHidden = false
                if !covered && !window.isKeyWindow { window.makeKey() }
                window.layoutIfNeeded()
            } else {
                guard !window.isHidden else { return }
                window.endEditing(true)
                let wasKey = window.isKeyWindow
                window.isHidden = true
                if wasKey { source.makeKey() }
            }
        }

        func detach() {
            observation = nil
            notifications.forEach(NotificationCenter.default.removeObserver)
            notifications.removeAll()
            if let scene = sourceWindow?.windowScene, AppLockSceneState.attachedScene === scene {
                AppLockSceneState.attachedScene = nil
            }
            sourceWindow?.accessibilityElementsHidden = false
            sourceWindow?.isUserInteractionEnabled = true
            let wasKey = gateWindow?.isKeyWindow == true
            gateWindow?.isHidden = true
            if wasKey { sourceWindow?.makeKey() }
            gateWindow = nil
            awaitingFirstPhase = false
            sourceWindow = nil
        }
    }
}

private struct GateContent: View {
    @ObservedObject var lock: FlintAppLock
    @AppStorage(FlintAppearancePreference.storageKey)
    private var appearanceRaw = FlintAppearancePreference.dark.rawValue

    private var appearance: FlintAppearancePreference {
        FlintAppearancePreference(rawValue: appearanceRaw) ?? .dark
    }

    var body: some View {
        Group {
            if (lock.isLocked || lock.state.pinStatus == .unavailable) && lock.state.phase == .active {
                PINGateView(lock: lock)
            } else {
                FlintBrand.ground.ignoresSafeArea()
            }
        }
        .preferredColorScheme(appearance.colorScheme)
    }
}
