import SwiftUI
import FlintCore
import UserNotifications
import UIKit

/// First run: Welcome, then the one permission Flint needs. "Not now" lands on Today, which
/// keeps offering Screen Time access until it is granted.
struct OnboardingView: View {
    @ObservedObject var auth: AuthorizationModel
    let onFinish: () -> Void
    @State private var page = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            if page == 0 {
                WelcomeView { withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.3)) { page = 1 } }
                    .transition(.opacity)
            } else {
                PermissionsView(auth: auth, onFinish: onFinish)
                    .transition(.opacity)
            }
        }
    }
}

/// Welcome screen: local-first promise before requesting Screen Time access.
private struct WelcomeView: View {
    let onBegin: () -> Void
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        ZStack {
            if colorScheme == .dark {
                EmberLandscape(horizonOffset: 20,
                               orbCenter: typeSize.isAccessibilitySize ? nil : CGPoint(x: 195, y: 470),
                               orbRadius: 64)
            } else {
                FlintGroundBackground(fadeHeight: 320, glow: 0.14)
            }
            GeometryReader { geometry in
                ScrollView {
                    VStack(spacing: 0) {
                        VStack(spacing: 14) {
                            FlintMark(size: 44)
                            Text("Flint")
                                .font(FlintFont.text(44, weight: .bold, relativeTo: .largeTitle))
                                .tracking(-1)
                                .foregroundStyle(FlintBrand.bone)
                                .accessibilityAddTraits(.isHeader)
                            Text("Make time for what matters.")
                                .flintTagline(19)
                                .frame(maxWidth: 280)
                        }
                        .padding(.top, typeSize.isAccessibilitySize ? 32 : 96)

                        Spacer(minLength: 32)
                        VStack(spacing: 14) {
                            promises
                            Button("Get started", action: onBegin)
                                .buttonStyle(EmberButtonStyle())
                            Text("Open source · built in the open")
                                .font(FlintFont.text(12, relativeTo: .caption))
                                .foregroundStyle(FlintBrand.stone)
                                .multilineTextAlignment(.center)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.bottom, 40)
                    .frame(minHeight: geometry.size.height)
                }
                .scrollBounceBehaviorBasedOnSize()
            }
        }
    }

    private var promises: some View {
        let items: [(icon: String, label: String)] = [
            ("lock", "Every feature free"),
            ("person.crop.circle.badge.xmark", "No account"),
            ("iphone", "Stays on your phone"),
        ]
        let large = typeSize.isAccessibilitySize
        let tiles = large ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout(spacing: 8))
        let tile = large ? AnyLayout(HStackLayout(spacing: 12)) : AnyLayout(VStackLayout(spacing: 6))
        return tiles {
            ForEach(items, id: \.label) { item in
                tile {
                    Image(systemName: item.icon)
                        .font(.system(size: 17, weight: .medium))
                        .foregroundStyle(FlintBrand.emberText)
                        .accessibilityHidden(true)
                    Text(item.label)
                        .font(FlintFont.text(12, weight: .semibold, relativeTo: .caption))
                        .foregroundStyle(FlintBrand.bone)
                        .multilineTextAlignment(large ? .leading : .center)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, maxHeight: large ? nil : .infinity, alignment: large ? .leading : .center)
                .padding(.horizontal, large ? 12 : 6)
                .padding(.vertical, 12)
                .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(FlintBrand.card.opacity(0.92)))
                .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(FlintBrand.border))
            }
        }
        .fixedSize(horizontal: false, vertical: !large)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Every feature free, no account, stays on your phone")
    }
}

/// Permissions step: explains local protection before Screen Time request, handles denied path
/// to Settings, and rechecks status on return.
private struct PermissionsView: View {
    @ObservedObject var auth: AuthorizationModel
    let onFinish: () -> Void
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var notifications = CompletionNotificationSettingsModel()
    @State private var skippedNotifications = false

    var body: some View {
        ZStack(alignment: .top) {
            FlintGroundBackground(fadeHeight: 260, glow: 0.12)

            GeometryReader { geometry in
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        stepHeader
                            .padding(.top, 10)

                        ZStack {
                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .fill(FlintBrand.ember.opacity(0.14))
                            Image(systemName: "shield")
                                .font(.system(size: 24, weight: .medium))
                                .foregroundStyle(FlintBrand.emberText)
                        }
                        .frame(width: 52, height: 52)
                        .accessibilityHidden(true)
                        .padding(.top, 24)

                        Text("Let Flint guard your focus.")
                            .flintTitle(32)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.top, 16)
                            .accessibilityAddTraits(.isHeader)

                        Text("Two permissions, asked once. Both stay on this iPhone and can be changed any time in Settings.")
                            .flintSecondary(15)
                            .lineSpacing(3)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.top, 10)

                        VStack(spacing: 12) {
                            permissionCard(
                                symbol: "lock",
                                title: "Block apps and sites",
                                detail: "Uses Screen Time to rest the apps you choose.",
                                badge: auth.isApproved ? "Allowed" : "Required",
                                highlighted: true)
                            permissionCard(
                                symbol: "bell",
                                title: "Tell me when a session ends",
                                detail: "One quiet notification. No streak nags.",
                                badge: LocalizedStringKey(notifications.statusText),
                                highlighted: false)
                        }
                        .padding(.top, 22)

                        notificationActions
                            .padding(.top, 10)

                        VStack(alignment: .leading, spacing: 10) {
                            checkLine("Your lists and history stay on this phone.")
                            checkLine("No account, no analytics, nothing uploaded.")
                        }
                        .padding(16)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(FlintBrand.card))
                        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(FlintBrand.border))
                        .padding(.top, 20)

                        Spacer(minLength: 24)
                        VStack(spacing: 8) {
                            AuthorizationControls(auth: auth, identifierPrefix: "onboarding.authorization", onApproved: onFinish)
                            Button(action: onFinish) {
                                Text("Not now")
                                    .font(FlintFont.text(14, weight: .semibold))
                                    .foregroundStyle(FlintBrand.mist)
                                    .frame(maxWidth: .infinity, minHeight: 44)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Skip setup for now")
                            .accessibilityInputLabels([Text("Not now"), Text("Skip setup for now")])
                            .accessibilityIdentifier("onboarding.skip")
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.top, 18)
                    }
                    .padding(.horizontal, 20)
                    .padding(.bottom, 36)
                    .frame(minHeight: geometry.size.height)
                }
                .clipped()
            }
        }
        .onAppear {
            auth.refresh()
            notifications.refresh()
        }
        .onChange(of: scenePhase) { phase in
            if phase == .active {
                auth.refresh()
                notifications.refresh()
                if auth.isApproved { onFinish() }
            }
        }
    }

    private var stepHeader: some View {
        let bars = HStack(spacing: 6) {
            Capsule().fill(FlintBrand.ember).frame(width: 28, height: 4)
            Capsule().fill(FlintBrand.border).frame(width: 28, height: 4)
        }
        .accessibilityHidden(true)
        let label = Text("Step 1 of 2")
            .font(FlintFont.text(12, weight: .semibold))
            .foregroundStyle(FlintBrand.mist)
            .fixedSize(horizontal: false, vertical: true)

        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 6) {
                bars
                Spacer(minLength: 8)
                label.fixedSize()
            }
            VStack(alignment: .leading, spacing: 6) {
                bars
                label
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func permissionCard(symbol: String, title: String, detail: String,
                                badge: LocalizedStringKey, highlighted: Bool) -> some View {
        let icon = ZStack {
            Circle().fill(highlighted ? FlintBrand.ember.opacity(0.14) : FlintBrand.bone(0.07))
            Image(systemName: symbol)
                .font(.system(size: 18, weight: .medium))
                .foregroundStyle(highlighted ? FlintBrand.emberText : FlintBrand.mist)
        }
        .frame(width: 44, height: 44)
        .accessibilityHidden(true)
        let copy = VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(FlintFont.text(15, weight: .semibold, relativeTo: .headline))
                .foregroundStyle(FlintBrand.bone)
                .fixedSize(horizontal: false, vertical: true)
            Text(detail)
                .font(FlintFont.text(13, relativeTo: .subheadline))
                .foregroundStyle(FlintBrand.mist)
                .fixedSize(horizontal: false, vertical: true)
        }
        let pillShape = RoundedRectangle(cornerRadius: typeSize.isAccessibilitySize ? 12 : 999, style: .continuous)
        let pill = Text(badge)
            .font(FlintFont.text(11, weight: .semibold, relativeTo: .caption2))
            .foregroundStyle(highlighted ? FlintBrand.emberText : FlintBrand.mist)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .frame(minHeight: 24)
            .background(pillShape.fill(highlighted ? FlintBrand.ember.opacity(0.16) : FlintBrand.bone(0.07)))
        return Group {
            if typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 12) {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 12) {
                            icon
                            Spacer(minLength: 8)
                            pill.fixedSize()
                        }
                        VStack(alignment: .leading, spacing: 8) {
                            icon
                            pill
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    copy
                }
            } else {
                HStack(spacing: 14) {
                    icon
                    copy
                    Spacer(minLength: 8)
                    pill.fixedSize()
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(FlintBrand.card))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous)
            .strokeBorder(highlighted ? FlintBrand.emberText.opacity(0.55) : FlintBrand.border))
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var notificationActions: some View {
        if notifications.status == .notDetermined && !skippedNotifications {
            let layout = typeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout(spacing: 8))
            layout {
                Button(notifications.isRequesting ? "Requesting…" : "Allow notifications", action: notifications.request)
                    .buttonStyle(GhostButtonStyle(tint: FlintBrand.bone, height: 44))
                    .disabled(notifications.isRequesting)
                    .accessibilityIdentifier("onboarding.notifications.request")
                Button { skippedNotifications = true } label: {
                    Text("Not now")
                        .font(FlintFont.text(13, weight: .semibold))
                        .foregroundStyle(FlintBrand.mist)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(minHeight: 44, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Skip optional notifications")
                .accessibilityInputLabels([Text("Not now"), Text("Skip optional notifications")])
                .accessibilityIdentifier("onboarding.notifications.skip")
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } else if notifications.showsSettingsLink {
            Link(destination: URL(string: UIApplication.openSettingsURLString)!) {
                Text("Open notification settings")
                    .font(FlintFont.text(14, weight: .semibold))
                    .foregroundStyle(FlintBrand.emberText)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .accessibilityIdentifier("onboarding.notifications.settings")
        }
    }

    private func checkLine(_ text: LocalizedStringKey) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "checkmark")
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(FlintBrand.emberText)
                .padding(.top, 3)
                .accessibilityHidden(true)
            Text(text)
                .font(FlintFont.text(13))
                .foregroundStyle(FlintBrand.mist)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

private extension View {
    @ViewBuilder func scrollBounceBehaviorBasedOnSize() -> some View {
        if #available(iOS 16.4, *) {
            scrollBounceBehavior(.basedOnSize)
        } else {
            self
        }
    }
}
