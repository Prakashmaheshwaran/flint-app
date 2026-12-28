import SwiftUI
import UIKit
import FlintCore

/// Compact Settings row placed under `Settings -> Rule protection` alongside App deletion.
struct EditDelaySettingsRow: View {
    @State private var readState: FlintEditDelayReadState = .absent
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        NavigationLink {
            EditDelaySettingsView()
        } label: {
            FlintCard(radius: 20, padding: EdgeInsets(top: 14, leading: 16, bottom: 14, trailing: 16)) {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) {
                        rowLabels
                        Spacer(minLength: 8)
                        valueAndChevron
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        rowLabels
                        valueAndChevron
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("settings.editDelay.row")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Edit Delay, \(Self.spokenValueText(for: readState))")
        .accessibilityHint("Opens Voluntary Edit Delay settings for inactive rules.")
        .onAppear(perform: refresh)
        .onChange(of: scenePhase) { if $0 == .active { refresh() } }
        .onReceive(NotificationCenter.default.publisher(for: .flintProtectionReconciled)) { _ in refresh() }
    }

    private var rowLabels: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("Edit Delay")
                .flintRowTitle()
                .fixedSize(horizontal: false, vertical: true)
            Text("Waiting period before weakening or deleting inactive rules")
                .flintSecondary(12)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var valueAndChevron: some View {
        HStack(spacing: 6) {
            Text(rowValueText)
                .font(FlintFont.text(13, weight: .semibold, relativeTo: .subheadline))
                .monospacedDigit()
                .foregroundStyle(readState == .unavailable ? FlintBrand.danger : FlintBrand.emberText)
                .fixedSize(horizontal: false, vertical: true)
            FlintChevron()
        }
    }

    static func spokenValueText(
        for readState: FlintEditDelayReadState,
        now: FlintLedgerInstant = FlintLedgerInstant(clock: .system)
    ) -> String {
        switch readState {
        case .absent:
            return "Off"
        case .unavailable:
            return "24-hour safety delay"
        case let .loaded(config):
            if let pending = config.pendingChange {
                let remaining = pending.anchor.remaining(at: now)
                return "Changing in \(FlintEditDelayFormatting.spokenRemaining(remaining))"
            }
            return config.duration.spokenLabel
        }
    }

    private var rowValueText: String {
        switch readState {
        case .absent:
            return "Off"
        case .unavailable:
            return "24-hour safety delay"
        case let .loaded(config):
            if let pending = config.pendingChange {
                let remaining = pending.anchor.remaining(at: FlintLedgerInstant(clock: .system))
                return "Changing in \(FlintEditDelayFormatting.displayRemaining(remaining))"
            }
            return config.duration.label
        }
    }

    private func refresh() {
        #if DEBUG
        if let fixture = EditDelayPreviewFixture.load() {
            readState = fixture.readState
            return
        }
        #endif
        readState = FlintEditDelayStore().readState()
    }
}

/// Settings -> Rule protection -> Edit Delay screen.
/// Uses vertical duration rows (safe at 375pt AX5), WCAG 2.1 tokens (zero `FlintBrand.ember` on
/// Light `FlintBrand.ground`), confirmation sheet with 48pt+ `BoneButtonStyle`, durable 24-hour
/// reset for `.unavailable`, and transition-only VoiceOver announcements.
struct EditDelaySettingsView: View {
    private struct ConfirmationPrompt: Identifiable {
        let id = UUID()
        let target: FlintEditDelayDuration
        let current: FlintEditDelayDuration
        let delaySeconds: TimeInterval?
        let isResetFromUnavailable: Bool
    }

    private let store: FlintEditDelayStore
    @State private var readState: FlintEditDelayReadState
    @State private var storageWritable: Bool
    @State private var prompt: ConfirmationPrompt?
    @State private var inlineFeedback: String?
    @State private var announcements = FlintEditDelayAnnouncementTracker()
    @State private var samplePendingDelay: FlintPendingEditDelay?
    @State private var sampleRuleName = "Bedtime"
    @State private var sampleActiveEnd: Date?
    @State private var isPreviewMode = false
    @State private var tickNow = Date()
    @Environment(\.scenePhase) private var scenePhase

    init(
        store: FlintEditDelayStore = FlintEditDelayStore(),
        initialState: FlintEditDelayReadState? = nil,
        storageWritable: Bool = true
    ) {
        self.store = store
        #if DEBUG
        if initialState == nil, let fixture = EditDelayPreviewFixture.load() {
            _readState = State(initialValue: fixture.readState)
            _storageWritable = State(initialValue: fixture.storageWritable)
            _samplePendingDelay = State(initialValue: fixture.samplePendingDelay)
            _sampleRuleName = State(initialValue: fixture.sampleRuleName)
            _sampleActiveEnd = State(initialValue: fixture.sampleActiveEnd)
            _isPreviewMode = State(initialValue: true)
            return
        }
        #endif
        _readState = State(initialValue: initialState ?? store.readState())
        _storageWritable = State(initialValue: storageWritable)
    }

    private var currentDuration: FlintEditDelayDuration? {
        readState.duration
    }

    static let explainerCopy =
        "Add a waiting period before you can weaken, turn off, or delete a saved rule while it isn't running. Applies to schedules outside their active hours, usage cooldowns between lockouts, and paused limits. Active blocks, daily limits, and the Instagram preset keep their own protection rules."

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Edit Delay")
                        .flintTitle(30)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityAddTraits(.isHeader)
                        .accessibilityIdentifier("editDelay.title")

                    Text(Self.explainerCopy)
                        .flintSecondary(14)
                        .lineSpacing(3)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("editDelay.explainer")
                }

                if readState == .unavailable {
                    unavailableCard
                }

                if let config = readState.config, let pending = config.pendingChange {
                    pendingSettingCard(pending)
                }

                if let samplePending = samplePendingDelay {
                    PendingEditDelayCard(
                        ruleName: sampleRuleName,
                        pending: samplePending,
                        activeOccurrenceEnd: sampleActiveEnd,
                        onCommitDelete: samplePending.status == .readyForHostDelete ? {
                            samplePendingDelay = nil
                            announce("Pending change for \(sampleRuleName) applied.")
                        } : nil,
                        onCancel: {
                            samplePendingDelay = nil
                            return true
                        }
                    )
                }

                durationList

                if let inlineFeedback {
                    Text(inlineFeedback)
                        .font(FlintFont.text(13, weight: .medium, relativeTo: .subheadline))
                        .foregroundStyle(FlintBrand.danger)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("editDelay.feedback")
                }

                Text("Turning Edit Delay off or making it shorter also waits out your current delay. Strengthening a rule applies right away and cancels any waiting change on it.")
                    .flintSecondary(13)
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 4)
                    .accessibilityIdentifier("editDelay.footnote")
            }
            .padding(20)
            .padding(.bottom, 28)
        }
        .background(FlintGroundBackground(fadeHeight: 200, glow: 0.10))
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $prompt) { item in
            confirmationSheet(item)
        }
        .onAppear {
            if !isPreviewMode {
                readState = store.reconcileSetting()
            }
        }
        .onChange(of: scenePhase) { phase in
            if phase == .active, !isPreviewMode {
                readState = store.reconcileSetting()
            }
        }
        .onReceive(Timer.publish(every: 15, on: .main, in: .common).autoconnect()) { tick in
            guard let pending = readState.config?.pendingChange else { return }
            tickNow = tick
            if !isPreviewMode && pending.anchor.remaining(at: FlintLedgerInstant(clock: .system)) <= 0 {
                readState = store.reconcileSetting()
            }
        }
    }

    private var unavailableCard: some View {
        FlintCard(radius: 20, padding: EdgeInsets(top: 16, leading: 16, bottom: 16, trailing: 16)) {
            VStack(alignment: .leading, spacing: 12) {
                Label("Edit Delay settings couldn't be read", systemImage: "exclamationmark.triangle")
                    .font(FlintFont.text(15, weight: .semibold, relativeTo: .headline))
                    .foregroundStyle(FlintBrand.danger)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("editDelay.unavailable.headline")

                Text("To keep your rules safe, Flint is using a 24-hour safety delay. You can start a 24-hour reset to turn Edit Delay off.")
                    .flintSecondary(13)
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)

                if storageWritable {
                    Button("Start 24-hour reset") {
                        prompt = ConfirmationPrompt(
                            target: .off,
                            current: .hours24,
                            delaySeconds: FlintEditDelayDuration.safetyFallback,
                            isResetFromUnavailable: true
                        )
                    }
                    .buttonStyle(BoneButtonStyle())
                    .accessibilityIdentifier("editDelay.reset24h.button")
                } else {
                    Text("Storage is currently unavailable. Try again after restarting Flint.")
                        .font(FlintFont.text(13, weight: .medium, relativeTo: .subheadline))
                        .foregroundStyle(FlintBrand.emberText)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("editDelay.storageUnavailable")
                }
            }
        }
        .accessibilityIdentifier("editDelay.unavailable.card")
    }

    private func pendingSettingCard(_ pending: FlintEditDelayPendingSetting) -> some View {
        let _ = tickNow
        let remaining = pending.anchor.remaining(at: FlintLedgerInstant(clock: .system))
        let displayRemaining = FlintEditDelayFormatting.displayRemaining(remaining)
        let spokenRemaining = FlintEditDelayFormatting.spokenRemaining(remaining)
        let headline = pending.isResetFromUnavailable
            ? "Resetting Edit Delay in \(displayRemaining)"
            : "Changing to \(pending.target.label) in \(displayRemaining)"
        let cancelTitle = pending.isResetFromUnavailable ? "Cancel reset" : "Cancel pending change"

        let baseVoiceOver = pending.isResetFromUnavailable
            ? "Edit Delay active. Resetting Edit Delay in \(spokenRemaining)."
            : "Edit Delay active. Changing to \(pending.target.spokenLabel) in \(spokenRemaining)."
        let voiceOverLabel = pending.anchor.reanchoredAfterReboot
            ? "\(baseVoiceOver) Your phone restarted, so the timer resumed from the last verified check."
            : baseVoiceOver

        return FlintCard(radius: 20, padding: EdgeInsets(top: 16, leading: 16, bottom: 16, trailing: 16)) {
            VStack(alignment: .leading, spacing: 10) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("EDIT DELAY ACTIVE")
                        .flintEyebrow(FlintBrand.emberText)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(headline)
                        .font(FlintFont.text(15, weight: .semibold, relativeTo: .headline))
                        .monospacedDigit()
                        .foregroundStyle(FlintBrand.bone)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("editDelay.setting.pending.headline")
                    if pending.anchor.reanchoredAfterReboot {
                        Text("Your phone restarted, so the timer resumed from the last verified check.")
                            .flintSecondary(12)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(voiceOverLabel)

                Button(cancelTitle) {
                    cancelSettingChange()
                }
                .buttonStyle(GhostButtonStyle(height: 44))
                .accessibilityIdentifier("editDelay.setting.pending.cancel")
            }
        }
        .accessibilityIdentifier("editDelay.setting.pending.card")
    }

    static func durationRowAccessibilityHint(readState: FlintEditDelayReadState) -> String {
        readState == .unavailable
            ? "Unavailable while the 24-hour safety delay is active. Use Start 24-hour reset above."
            : ""
    }

    private var durationList: some View {
        let isUnavailable = readState == .unavailable
        return VStack(spacing: 0) {
            ForEach(Array(FlintEditDelayDuration.allCases.enumerated()), id: \.element.id) { index, option in
                let selected = currentDuration == option
                Button {
                    selectDuration(option)
                } label: {
                    HStack(spacing: 12) {
                        Text(option.label)
                            .font(FlintFont.text(15, weight: .semibold, relativeTo: .headline))
                            .foregroundStyle(isUnavailable ? FlintBrand.mist : FlintBrand.bone)
                            .fixedSize(horizontal: false, vertical: true)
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
                        if index < FlintEditDelayDuration.allCases.count - 1 { FlintHairline() }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(isUnavailable)
                .accessibilityLabel(option.spokenLabel)
                .accessibilityHint(Self.durationRowAccessibilityHint(readState: readState))
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityIdentifier("editDelay.option.\(option.rawValue)")
            }
        }
        .opacity(isUnavailable ? 0.65 : 1)
        .padding(.horizontal, 16)
        .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(FlintBrand.card))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(FlintBrand.border))
    }

    private func confirmationSheet(_ item: ConfirmationPrompt) -> some View {
        let title: String
        let bodyCopy: String
        let primaryTitle: String
        if item.isResetFromUnavailable {
            title = "Start 24-hour reset?"
            bodyCopy = "Edit Delay will stay on a 24-hour safety delay for 24 hours, then turn off automatically. You can cancel anytime."
            primaryTitle = "Start 24-hour reset"
        } else if let delay = item.delaySeconds {
            let label = FlintEditDelayDuration.label(for: delay)
            let adjective = FlintEditDelayDuration.adjectiveLabel(for: delay)
            title = "Wait \(label) to change Edit Delay to \(item.target.label)?"
            bodyCopy = "Your current \(adjective) delay stays active until the waiting period finishes. You can cancel anytime."
            primaryTitle = "Start \(adjective) delay"
        } else if item.current == .off {
            title = "Turn on \(item.target.adjectiveLabel) Edit Delay?"
            bodyCopy = "Weakening, turning off, or deleting an inactive rule will wait \(item.target.label) before taking effect. Turning this setting off later will also wait \(item.target.label)."
            primaryTitle = "Turn on Edit Delay"
        } else {
            title = "Increase Edit Delay to \(item.target.label)?"
            bodyCopy = "Weakening, turning off, or deleting an inactive rule will wait \(item.target.label) before taking effect. Turning this setting off later will also wait \(item.target.label)."
            primaryTitle = "Increase to \(item.target.label)"
        }

        return ZStack {
            FlintBrand.ground.ignoresSafeArea()
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 18) {
                    FlintSheetGrabber()
                    Text(title)
                        .flintTitle(26)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityAddTraits(.isHeader)
                        .accessibilityIdentifier("editDelay.confirm.title")
                    Text(bodyCopy)
                        .flintSecondary(15)
                        .lineSpacing(3)
                        .fixedSize(horizontal: false, vertical: true)
                    VStack(spacing: 10) {
                        Button(primaryTitle) {
                            commitConfirmation(item)
                        }
                        .buttonStyle(BoneButtonStyle())
                        .accessibilityIdentifier("editDelay.confirm.primary")

                        Button("Cancel") {
                            prompt = nil
                        }
                        .buttonStyle(QuietButtonStyle())
                        .accessibilityIdentifier("editDelay.confirm.cancel")
                    }
                    .padding(.top, 8)
                }
                .padding(20)
            }
        }
        .presentationDragIndicator(.hidden)
    }

    private func selectDuration(_ target: FlintEditDelayDuration) {
        inlineFeedback = nil
        let current = currentDuration ?? .off
        guard target != current || readState.config?.pendingChange != nil else { return }

        if isPreviewMode {
            let delay: TimeInterval? = target < current ? current.seconds : nil
            prompt = ConfirmationPrompt(target: target, current: current, delaySeconds: delay, isResetFromUnavailable: false)
            return
        }

        switch store.requestChange(to: target, confirmed: false, origin: .interactive) {
        case let .confirmationRequired(t, c, delay):
            prompt = ConfirmationPrompt(target: t, current: c, delaySeconds: delay, isResetFromUnavailable: false)
        case let .applied(config):
            readState = .loaded(config)
            announce("Edit Delay set to \(config.duration.spokenLabel).")
        case let .queued(config):
            readState = .loaded(config)
            announce("Pending Edit Delay change queued.")
        case .interactiveOriginRequired, .unavailable:
            setInlineFeedback("Couldn't update Edit Delay right now. Try again.")
        }
    }

    private func commitConfirmation(_ item: ConfirmationPrompt) {
        prompt = nil
        inlineFeedback = nil

        if isPreviewMode {
            let now = FlintLedgerInstant(clock: .system)
            if item.isResetFromUnavailable {
                let pending = FlintEditDelayPendingSetting(
                    target: .off,
                    anchor: FlintEditDelayAnchor(duration: 86_400, remainingSeconds: 86_400, instant: now),
                    isResetFromUnavailable: true
                )
                readState = .loaded(FlintEditDelayConfig(duration: .hours24, pendingChange: pending))
                announce("24-hour Edit Delay reset started.")
            } else if let delay = item.delaySeconds {
                let pending = FlintEditDelayPendingSetting(
                    target: item.target,
                    anchor: FlintEditDelayAnchor(duration: delay, remainingSeconds: delay, instant: now)
                )
                readState = .loaded(FlintEditDelayConfig(duration: item.current, pendingChange: pending))
                announce("Edit Delay change queued for \(FlintEditDelayFormatting.spokenRemaining(delay)).")
            } else {
                readState = .loaded(FlintEditDelayConfig(duration: item.target))
                announce("Edit Delay set to \(item.target.spokenLabel).")
            }
            return
        }

        let outcome: FlintEditDelaySettingOutcome
        if item.isResetFromUnavailable {
            outcome = store.startUnavailableReset(confirmed: true, origin: .interactive)
        } else {
            outcome = store.requestChange(to: item.target, confirmed: true, origin: .interactive)
        }

        switch outcome {
        case let .applied(config):
            readState = .loaded(config)
            announce("Edit Delay set to \(config.duration.spokenLabel).")
            NotificationCenter.default.post(name: .flintProtectionConfigurationChanged, object: nil)
        case let .queued(config):
            readState = .loaded(config)
            let msg = item.isResetFromUnavailable
                ? "24-hour Edit Delay reset started."
                : "Edit Delay change queued."
            announce(msg)
            NotificationCenter.default.post(name: .flintProtectionConfigurationChanged, object: nil)
        case .confirmationRequired, .interactiveOriginRequired, .unavailable:
            readState = store.readState()
            setInlineFeedback("Couldn't update Edit Delay right now. Try again.")
        }
    }

    private func cancelSettingChange() {
        inlineFeedback = nil
        if isPreviewMode {
            if case var .loaded(config) = readState {
                config.pendingChange = nil
                readState = .loaded(config)
                announce("Pending Edit Delay change cancelled.")
            }
            return
        }
        switch store.cancelPendingChange(origin: .interactive) {
        case let .applied(config), let .queued(config):
            readState = .loaded(config)
            announce("Pending Edit Delay change cancelled.")
            NotificationCenter.default.post(name: .flintProtectionConfigurationChanged, object: nil)
        default:
            setInlineFeedback("Couldn't cancel the pending change right now.")
        }
    }

    private func setInlineFeedback(_ message: String) {
        inlineFeedback = message
        UIAccessibility.post(notification: .announcement, argument: message)
    }

    private func announce(_ summary: String) {
        if let spoken = announcements.announcement(for: .settingChanged(summary)) {
            UIAccessibility.post(notification: .announcement, argument: spoken)
        }
    }
}
