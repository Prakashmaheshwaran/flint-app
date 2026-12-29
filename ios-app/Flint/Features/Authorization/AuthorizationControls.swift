import SwiftUI
import UIKit
import FlintCore

/// Shared recovery actions keep every permission entry point consistent with the model guard.
struct AuthorizationControls: View {
    @ObservedObject var auth: AuthorizationModel
    let identifierPrefix: String
    var onApproved: () -> Void = {}
    @Environment(\.openURL) private var openURL
    @State private var settingsUnavailable = false

    static let settingsUnavailableMessage =
        "Settings couldn’t be opened. Open the Settings app manually, then check Flint’s Screen Time access."

    static func primaryActionTitle(
        isApproved: Bool,
        isDenied: Bool,
        isRequesting: Bool,
        lastError: String?
    ) -> String {
        if isDenied { return "Open Settings" }
        if isApproved { return "Continue" }
        if isRequesting { return "Requesting access…" }
        return lastError == nil ? "Allow Screen Time" : "Retry Screen Time"
    }

    var body: some View {
        VStack(spacing: 12) {
            if auth.status == .denied {
                Text("Screen Time access is off. Open Settings to view Flint’s settings, or go to Settings → Screen Time → Apps with Screen Time Access. Enable Flint if it’s listed, then return here.")
                    .flintSecondary(14)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("\(identifierPrefix).guidance")
                Button {
                    guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
                    openURL(url) { settingsUnavailable = !$0 }
                } label: { actionLabel("Open Settings") }
                .buttonStyle(EmberButtonStyle())
                .accessibilityIdentifier("\(identifierPrefix).action")
                Button {
                    auth.refresh()
                    if auth.isApproved { onApproved() }
                } label: { secondaryLabel("Check access again") }
                .buttonStyle(.plain)
                .accessibilityIdentifier("\(identifierPrefix).check")
                if settingsUnavailable {
                    feedback(LocalizedStringKey(Self.settingsUnavailableMessage))
                }
            } else if auth.isApproved {
                Button(action: onApproved) {
                    actionLabel("Continue")
                }
                .buttonStyle(EmberButtonStyle())
                .accessibilityIdentifier("\(identifierPrefix).action")
            } else {
                if let error = auth.lastError { feedback(LocalizedStringKey(error)) }
                Button {
                    Task {
                        await auth.requestAuthorization()
                        if auth.isApproved { onApproved() }
                    }
                } label: {
                    actionLabel(LocalizedStringKey(Self.primaryActionTitle(
                        isApproved: auth.isApproved,
                        isDenied: false,
                        isRequesting: auth.isRequesting,
                        lastError: auth.lastError
                    )))
                }
                .buttonStyle(EmberButtonStyle())
                .disabled(auth.isRequesting)
                .accessibilityIdentifier("\(identifierPrefix).action")
                if auth.isRequesting {
                    Button { auth.cancelRequest() } label: { secondaryLabel("Stop waiting") }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("\(identifierPrefix).cancel")
                }
            }
        }
        // Errors appear without moving focus; say them so VoiceOver users hear why nothing changed.
        .onChange(of: auth.lastError) { error in
            guard let error else { return }
            UIAccessibility.post(notification: .announcement, argument: error)
        }
        .onChange(of: settingsUnavailable) { unavailable in
            guard unavailable else { return }
            UIAccessibility.post(notification: .announcement, argument: Self.settingsUnavailableMessage)
        }
    }

    private func actionLabel(_ title: LocalizedStringKey) -> some View {
        Text(title)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
    }

    private func secondaryLabel(_ title: LocalizedStringKey) -> some View {
        Text(title)
            .font(FlintFont.text(14, weight: .medium))
            .foregroundStyle(FlintBrand.bone)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            // Size the label itself so both the hit region and accessibility frame are 44pt+.
            .frame(maxWidth: .infinity, minHeight: 44)
            .contentShape(Rectangle())
    }

    private func feedback(_ message: LocalizedStringKey) -> some View {
        Text(message)
            .font(FlintFont.text(13))
            .foregroundStyle(FlintBrand.danger)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity)
            .accessibilityIdentifier("\(identifierPrefix).error")
    }
}
