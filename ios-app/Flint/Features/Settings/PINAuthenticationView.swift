import SwiftUI
import UIKit
import FlintCore

/// Lightweight 1 Hz countdown driver attached in `.background` so `ScrollViewReader` and
/// input fields keep a single stable SwiftUI identity across lockout transitions while
/// ticking stops completely whenever no active lockout is running.
struct PINLockoutCountdownTicker: View {
    let active: Bool
    let onTick: () -> Void

    var body: some View {
        if active {
            ActiveTimeline(onTick: onTick)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }

    private struct ActiveTimeline: View {
        let onTick: () -> Void
        @State private var anchor = Date()

        var body: some View {
            TimelineView(.periodic(from: anchor, by: 1)) { context in
                Color.clear
                    .onChange(of: context.date) { _ in onTick() }
            }
        }
    }
}

/// Current-PIN authentication intentionally accepts legacy values of any length. New-PIN
/// validation belongs to the setup form, not this challenge or the app-open gate.
struct PINAuthenticationView: View {
    let title: String
    @ObservedObject var appLock: FlintAppLock
    let authenticate: (String) -> FlintAppLock.AuthOutcome
    let onSuccess: () -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pin = ""
    @State private var showError = false
    @State private var actionFailedMessage: String?
    @State private var countdownTick: UInt = 0
    @State private var announcementTracker = FlintPINAnnouncementTracker()
    @FocusState private var pinFocused: Bool

    private var isUnavailable: Bool {
        appLock.state.pinStatus == .unavailable
    }

    private var shouldTickCountdown: Bool {
        appLock.state.pinStatus == .set
            && appLock.state.phase == .active
            && appLock.state.lockoutCooldownSeconds > 0
    }

    var body: some View {
        let remaining = currentRemainingLockout(tick: countdownTick)
        NavigationStack {
            contentScrollView(remaining: remaining)
                .background {
                    PINLockoutCountdownTicker(
                        active: shouldTickCountdown,
                        onTick: {
                            countdownTick &+= 1
                            handleCountdownTick()
                        }
                    )
                }
                .background(FlintGroundBackground())
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { dismiss() }
                    }
                    ToolbarItemGroup(placement: .keyboard) {
                        Spacer()
                        Button("Done") { dismissKeypad() }
                    }
                }
                .onAppear {
                    appLock.reconcileLockout()
                    let currentRemaining = appLock.remainingLockout()
                    announcementTracker.sync(remaining: currentRemaining)
                    if FlintPINLockoutFormatting.wholeSeconds(remaining: currentRemaining) > 0 || isUnavailable {
                        dismissKeypad()
                    }
                }
                .onChange(of: appLock.state.phase) { phase in
                    if phase == .active {
                        handlePhaseActivated()
                    }
                }
                .onChange(of: appLock.state.pinStatus) { status in
                    if status == .unavailable {
                        pin = ""
                        showError = false
                        actionFailedMessage = nil
                        announcementTracker.reset()
                        dismissKeypad()
                    }
                }
                .onChange(of: pin) { newValue in
                    if !newValue.isEmpty {
                        showError = false
                        actionFailedMessage = nil
                    }
                }
                .onDisappear {
                    pin = ""
                    showError = false
                    actionFailedMessage = nil
                    pinFocused = false
                }
        }
    }

    private func currentRemainingLockout(tick _: UInt) -> TimeInterval {
        appLock.remainingLockout()
    }

    private func contentScrollView(remaining: TimeInterval) -> some View {
        let isLockedOut = FlintPINLockoutFormatting.wholeSeconds(remaining: remaining) > 0
        return ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: 20) {
                    Text("Enter your current PIN")
                        .flintSecondary(16)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)

                    SecureField("Current PIN", text: $pin)
                        .keyboardType(.numberPad)
                        .textContentType(.password)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .multilineTextAlignment(.center)
                        .font(FlintFont.text(22))
                        .foregroundStyle(FlintBrand.bone)
                        .padding(14)
                        .frame(minHeight: 52)
                        .fixedSize(horizontal: false, vertical: true)
                        .background(RoundedRectangle(cornerRadius: 12).fill(FlintBrand.card))
                        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(FlintBrand.controlBorder))
                        .focused($pinFocused)
                        .disabled(isLockedOut || isUnavailable)
                        .opacity((isLockedOut || isUnavailable) ? 0.5 : 1)
                        .accessibilityIdentifier("current-pin")
                        .accessibilityHint(isLockedOut ? "Disabled during wait" : "")
                        .id("current-pin-field")

                    if isUnavailable {
                        Text("Flint couldn’t verify your saved PIN right now.")
                            .font(FlintFont.text(14, weight: .medium, relativeTo: .footnote))
                            .foregroundStyle(FlintBrand.danger)
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                            .id("pin-auth-feedback")
                    } else if isLockedOut {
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
                                if appLock.state.lockoutReanchoredAfterReboot {
                                    Text("The wait restarted after your iPhone restarted.")
                                        .font(FlintFont.text(13))
                                        .foregroundStyle(FlintBrand.mist)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                                Text("You can close this sheet and try again after the wait.")
                                    .font(FlintFont.text(13))
                                    .foregroundStyle(FlintBrand.mist)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .id("pin-auth-feedback")
                    } else if let actionFailedMessage {
                        Text(actionFailedMessage)
                            .font(FlintFont.text(14, weight: .medium, relativeTo: .footnote))
                            .foregroundStyle(FlintBrand.danger)
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                            .id("pin-auth-feedback")
                    } else if showError {
                        Text(FlintPINLockoutFormatting.wrongPINMessage(attemptsBeforeLockout: appLock.state.attemptsBeforeLockout))
                            .font(FlintFont.text(14, weight: .medium, relativeTo: .footnote))
                            .foregroundStyle(FlintBrand.danger)
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                            .id("pin-auth-feedback")
                    }

                    if !isUnavailable {
                        Button("Continue", action: submit)
                            .buttonStyle(EmberButtonStyle())
                            .disabled(pin.isEmpty || isLockedOut)
                            .accessibilityHint(PINActionAccessibilityHints.continueHint(
                                pinEmpty: pin.isEmpty,
                                isLockedOut: isLockedOut,
                                remaining: remaining
                            ))
                    }
                }
                .padding(24)
            }
            .scrollBounceBehaviorBasedOnSizeIfAvailable()
            .onChange(of: pinFocused) { focused in
                guard focused else { return }
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) {
                    proxy.scrollTo("current-pin-field", anchor: .center)
                }
            }
            .onChange(of: isLockedOut) { lockedOut in
                guard lockedOut else { return }
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) {
                    proxy.scrollTo("pin-auth-feedback", anchor: .center)
                }
            }
        }
    }

    private func submit() {
        guard !pin.isEmpty, !isUnavailable else { return }
        let outcome = authenticate(pin)
        pin = ""
        switch outcome {
        case .succeeded:
            showError = false
            actionFailedMessage = nil
            announcementTracker.reset()
            onSuccess()
            dismiss()
        case .unavailable:
            showError = false
            actionFailedMessage = nil
            announcementTracker.reset()
            dismissKeypad()
            DispatchQueue.main.async {
                UIAccessibility.post(notification: .announcement,
                                     argument: String(localized: "Flint couldn’t verify your saved PIN right now."))
            }
        case .storageWriteFailed:
            showError = false
            let message = String(localized: "Couldn’t update your PIN right now. Please try again.")
            actionFailedMessage = message
            DispatchQueue.main.async {
                UIAccessibility.post(notification: .announcement, argument: message)
            }
        case .lockedOut:
            showError = false
            actionFailedMessage = nil
            dismissKeypad()
            let announcement = announcementTracker.onFailedAttempt(
                remaining: appLock.remainingLockout(),
                attemptsBeforeLockout: appLock.state.attemptsBeforeLockout,
                includesRecoveryHint: false
            )
            DispatchQueue.main.async {
                UIAccessibility.post(notification: .announcement, argument: announcement)
            }
        case .wrongPIN:
            actionFailedMessage = nil
            showError = true
            let announcement = announcementTracker.onFailedAttempt(
                remaining: 0,
                attemptsBeforeLockout: appLock.state.attemptsBeforeLockout,
                includesRecoveryHint: false
            )
            DispatchQueue.main.async {
                UIAccessibility.post(notification: .announcement, argument: announcement)
            }
        case .rejected:
            showError = false
            actionFailedMessage = nil
        }
    }

    private func handlePhaseActivated() {
        guard appLock.state.pinStatus == .set else {
            announcementTracker.reset()
            return
        }
        appLock.reconcileLockout()
        countdownTick &+= 1
        handleCountdownTick()
    }

    private func handleCountdownTick() {
        guard appLock.state.pinStatus == .set else {
            announcementTracker.reset()
            return
        }
        let wholeSeconds = FlintPINLockoutFormatting.wholeSeconds(remaining: appLock.remainingLockout())
        if wholeSeconds == 0 {
            appLock.reconcileLockout()
        }
        if let announcement = announcementTracker.onTick(
            remaining: TimeInterval(wholeSeconds),
            includesRecoveryHint: false
        ) {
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
