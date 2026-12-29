import SwiftUI
import UIKit
import FlintCore

/// Dual opt-in app-deletion restriction controls in You -> App deletion.
/// Keeps the existing Hardcore-only preference independent from the new default-off
/// all-finite-active-blocks preference, while showing one unified effective Screen Time status.
struct FlintRemovalGuardSetting: View {
    @State private var dual = FlintRemovalGuardSettings.DualStatus()
    @State private var busy = true
    @State private var pendingDisclosure: FlintRemovalGuardScope?
    @State private var feedback: String?
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        FlintCard(radius: 20, padding: EdgeInsets(top: 16, leading: 16, bottom: 16, trailing: 16)) {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("App deletion")
                        .font(FlintFont.text(13, weight: .semibold, relativeTo: .subheadline))
                        .foregroundStyle(FlintBrand.emberText)
                        .accessibilityAddTraits(.isHeader)
                    Text(effectiveSummary)
                        .font(FlintFont.text(13, weight: .medium, relativeTo: .subheadline))
                        .foregroundStyle(dual.isUnavailable || !dual.isAuthorized ? FlintBrand.danger : FlintBrand.mist)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("settings.removalGuard.effectiveStatus")
                }

                FlintHairline()

                // 1. Hardcore & strict rules preference.
                VStack(alignment: .leading, spacing: 8) {
                    Toggle(isOn: Binding(get: { dual.hardcore.enabled }, set: { enabled in
                        if enabled { pendingDisclosure = .hardcoreOnly } else { change(scope: .hardcoreOnly, enabled: false) }
                    })) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Restrict app deletion during Hardcore & strict rules").flintRowTitle()
                            Text(preferenceCaption(for: dual.hardcore, scopeLabel: "future Hardcore & strict rules"))
                                .flintSecondary(13)
                                .fixedSize(horizontal: false, vertical: true)
                            Text("Covers Hardcore blocks plus Instagram Preset, Delayed Blocks, and Usage Cooldowns.")
                                .font(FlintFont.text(12, relativeTo: .footnote))
                                .foregroundStyle(FlintBrand.mist)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .toggleStyle(EmberToggleStyle())
                    .disabled(busy || dual.hardcore.unavailable || !dual.isAuthorized)
                    .accessibilityIdentifier("settings.removalGuard.toggle")

                    if dual.hardcore.pendingOff {
                        Text(pendingOffCopy(until: dual.hardcore.pendingOffUntil, commitmentLabel: "current Hardcore & strict rules"))
                            .flintSecondary(13)
                            .fixedSize(horizontal: false, vertical: true)
                        Button { pendingDisclosure = .hardcoreOnly } label: {
                            Text("Keep Hardcore & strict rules on")
                                .font(FlintFont.text(15, weight: .medium))
                                .foregroundStyle(FlintBrand.emberText)
                                .multilineTextAlignment(.leading)
                                .fixedSize(horizontal: false, vertical: true)
                                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(busy || dual.hardcore.unavailable || !dual.isAuthorized)
                        .accessibilityIdentifier("settings.removalGuard.cancelPendingOff")
                    }
                }

                FlintHairline()

                // 2. New independent opt-in preference for any finite active block.
                VStack(alignment: .leading, spacing: 8) {
                    Toggle(isOn: Binding(get: { dual.allFinite.enabled }, set: { enabled in
                        if enabled { pendingDisclosure = .allFiniteActiveBlocks } else { change(scope: .allFiniteActiveBlocks, enabled: false) }
                    })) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Restrict app deletion during any timed block").flintRowTitle()
                            Text(preferenceCaption(for: dual.allFinite, scopeLabel: "future timed blocks"))
                                .flintSecondary(13)
                                .fixedSize(horizontal: false, vertical: true)
                            Text("Also covers timed Easy and Harder sessions, schedules, Sleep, and limits. Excludes open-ended Easy focus.")
                                .font(FlintFont.text(12, relativeTo: .footnote))
                                .foregroundStyle(FlintBrand.mist)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .toggleStyle(EmberToggleStyle())
                    .disabled(busy || dual.allFinite.unavailable || !dual.isAuthorized)
                    .accessibilityIdentifier("settings.removalGuard.allFinite.toggle")

                    if dual.allFinite.pendingOff {
                        Text(pendingOffCopy(until: dual.allFinite.pendingOffUntil, commitmentLabel: "current timed blocks"))
                            .flintSecondary(13)
                            .fixedSize(horizontal: false, vertical: true)
                        Button { pendingDisclosure = .allFiniteActiveBlocks } label: {
                            Text("Keep timed-block restriction on")
                                .font(FlintFont.text(15, weight: .medium))
                                .foregroundStyle(FlintBrand.emberText)
                                .multilineTextAlignment(.leading)
                                .fixedSize(horizontal: false, vertical: true)
                                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(busy || dual.allFinite.unavailable || !dual.isAuthorized)
                        .accessibilityIdentifier("settings.removalGuard.allFinite.cancelPendingOff")
                    }
                }

                if let feedback {
                    Text(feedback)
                        .flintSecondary(13)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Text("Blocks deleting any app on this iPhone while a covered block is active. Open-ended Easy focus without a set end time is excluded. Results vary by iOS version. Recovery remains in You → Emergency Pass (when available) and iOS Settings → Screen Time.")
                    .font(FlintFont.text(12, relativeTo: .footnote))
                    .foregroundStyle(FlintBrand.mist)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .confirmationDialog(
            "Restrict app deletion?",
            isPresented: Binding(
                get: { pendingDisclosure != nil },
                set: { if !$0 { pendingDisclosure = nil } }
            ),
            titleVisibility: .visible
        ) {
            if pendingDisclosure == .allFiniteActiveBlocks {
                Button("Enable for future timed blocks") {
                    pendingDisclosure = nil
                    change(scope: .allFiniteActiveBlocks, enabled: true)
                }
            } else {
                Button("Enable for future Hardcore & strict rules") {
                    pendingDisclosure = nil
                    change(scope: .hardcoreOnly, enabled: true)
                }
            }
            Button("Cancel", role: .cancel) { pendingDisclosure = nil }
        } message: {
            Text(pendingDisclosure == .allFiniteActiveBlocks
                ? FlintRemovalGuardSettings.allFiniteDisclosure
                : FlintRemovalGuardSettings.disclosure)
        }
        .task { await refresh() }
        .onChange(of: scenePhase) { if $0 == .active { Task { await refresh() } } }
        .onReceive(NotificationCenter.default.publisher(for: .flintProtectionReconciled)) { _ in
            Task { await refresh() }
        }
    }

    private var effectiveSummary: String {
        if !dual.isAuthorized { return "Needs Screen Time access" }
        if dual.isUnavailable { return "State unavailable" }
        if let until = dual.effectiveActiveUntil {
            let formatted = until.formatted(date: .abbreviated, time: .shortened)
            let bothPendingOrOff = (!dual.hardcore.enabled || dual.hardcore.pendingOff)
                && (!dual.allFinite.enabled || dual.allFinite.pendingOff)
            return bothPendingOrOff ? "Turning off after \(formatted)" : "Active until \(formatted)"
        }
        if dual.hardcore.enabled || dual.allFinite.enabled {
            return "Ready for future blocks"
        }
        return "Off"
    }

    private func preferenceCaption(for status: FlintRemovalGuardSettings.Status, scopeLabel: String) -> String {
        if !dual.isAuthorized { return "Needs Screen Time access" }
        if status.unavailable { return "State unavailable" }
        if status.pendingOff {
            if let until = status.pendingOffUntil {
                return "Turning off after \(until.formatted(date: .abbreviated, time: .shortened))"
            }
            return "Turning off after current blocks end"
        }
        if status.enabled {
            return status.label == "Requested" ? "On for \(scopeLabel)" : status.label
        }
        return "Off"
    }

    private func pendingOffCopy(until: Date?, commitmentLabel: String) -> String {
        if let until {
            return "Turning off when \(commitmentLabel) end (\(until.formatted(date: .abbreviated, time: .shortened))). New blocks will not request this guard."
        }
        return "Turning off when \(commitmentLabel) end. New blocks will not request this guard."
    }

    @MainActor private func refresh() async {
        busy = true
        dual = await Task.detached(priority: .userInitiated) { FlintRemovalGuardSettings().dualStatus() }.value
        busy = false
    }

    static func feedbackMessage(
        for result: FlintRemovalGuardSettings.Change,
        scope: FlintRemovalGuardScope
    ) -> String? {
        switch result {
        case .saved:
            return nil
        case let .deferred(until):
            let label = scope == .allFiniteActiveBlocks ? "Current timed blocks" : "Current Hardcore & strict rules"
            return "Off requested. \(label) keep their accepted guard until \(until.formatted(date: .abbreviated, time: .shortened))."
        case .unavailable:
            return "Protection state is unavailable. Your saved preference was retained. Try again after recovery."
        case .disclosureRequired:
            return "Read and accept the disclosure before enabling."
        }
    }

    @MainActor private func change(scope: FlintRemovalGuardScope, enabled: Bool) {
        guard !busy else { return }
        busy = true
        Task {
            let result = await Task.detached(priority: .userInitiated) {
                FlintRemovalGuardSettings().request(scope: scope, enabled: enabled, disclosureAccepted: enabled)
            }.value
            feedback = Self.feedbackMessage(for: result, scope: scope)
            if let feedback {
                UIAccessibility.post(notification: .announcement, argument: feedback)
            }
            await refresh()
        }
    }
}
