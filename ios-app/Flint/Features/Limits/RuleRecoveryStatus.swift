import SwiftUI
import FlintCore

/// Registration survives a pass. It is not evidence that rules are currently enforced.
enum RuleRecoveryStatus: Equatable {
    case enforcing, paused(Date), applying, unavailable

    init(_ status: FlintEmergencyPassStatus?, now: Date = Date()) {
        guard let status else { self = .unavailable; return }
        if status.needsApplication { self = .applying; return }
        guard status.pass.eligibility != .unavailable else { self = .unavailable; return }
        if status.pass.isRecovering {
            guard let end = status.recoveryUntil, end > now, end <= .distantFuture else {
                self = .unavailable
                return
            }
            self = .paused(end)
        } else {
            self = .enforcing
        }
    }

    var deadline: Date? {
        if case let .paused(end) = self { return end }
        return nil
    }

    var message: String? {
        switch self {
        case .enforcing: return nil
        case let .paused(end): return "Emergency Pass paused protection until \(FlintEmergencyPassStatus.dateText(end))."
        case .applying: return "Recovery needs to finish. Some blocks may still be active."
        case .unavailable: return "Flint can’t verify recovery right now. Blocks may still be active."
        }
    }

    func caption(_ registration: FlintRuleProtectionStatus) -> String {
        if registration == .off || self == .enforcing { return registration.label }
        let text: String
        switch self {
        case .enforcing: return registration.label
        case .paused: text = "Paused for recovery"
        case .applying: text = "Recovery pending"
        case .unavailable: text = "Recovery status unavailable"
        }
        return registration == .registered ? text : "\(text) · \(registration.label)"
    }

    func headline(healthy: Bool) -> String {
        switch self {
        case .enforcing: return healthy ? "Protection is healthy" : "Protection needs attention"
        case .paused: return healthy ? "Protection paused for recovery" : "Recovery active · Needs attention"
        case .applying: return "Recovery needs to finish"
        case .unavailable: return "Protection state unavailable"
        }
    }

    func background(healthy: Bool, checked: Bool, stale: Bool) -> String {
        switch self {
        case .paused: return "Paused for recovery"
        case .applying: return "Recovery pending"
        case .unavailable: return "Unavailable"
        case .enforcing:
            if !checked { return "Not checked" }
            if stale { return "Check needed" }
            return healthy ? "Running" : "Needs attention"
        }
    }

    static func checkedLine(_ observedAt: Date?, now: Date = Date()) -> String {
        guard let observedAt else { return "Never checked" }
        let elapsed = now.timeIntervalSince(observedAt)
        guard elapsed >= 0, observedAt >= .distantPast, now <= .distantFuture,
              let minutes = Int(exactly: (elapsed / 60).rounded(.down)) else { return "Check time unavailable" }
        if minutes < 1 { return "Checked just now" }
        if minutes == 1 { return "Checked a minute ago" }
        if minutes < 60 { return "Checked \(minutes) minutes ago" }
        let hours = minutes / 60
        return hours == 1 ? "Checked an hour ago" : "Checked \(hours) hours ago"
    }
}

/// Opening the pass never spends it. All decisions stay in the existing confirmation sheet.
struct RuleEmergencyAccess: View {
    let refresh: () -> Void
    @State private var presented = false

    var body: some View {
        Button("Emergency Pass") { presented = true }
            .buttonStyle(GhostButtonStyle(height: 44))
            .accessibilityHint("Review availability and options before using a pass.")
            .sheet(isPresented: $presented, onDismiss: refresh) {
                EmergencyPassSheet(onKeep: { presented = false }, onApplied: refresh)
            }
    }
}

struct RuleRecoveryBanner: View {
    let recovery: RuleRecoveryStatus
    let retry: () -> Void

    var body: some View {
        if let message = recovery.message {
            FlintCard(radius: 20, padding: EdgeInsets(top: 16, leading: 16, bottom: 16, trailing: 16)) {
                Text(message)
                    .font(FlintFont.text(15, weight: .semibold, relativeTo: .headline))
                    .foregroundStyle(FlintBrand.bone)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                if recovery.deadline == nil {
                    Button("Check again", action: retry)
                        .buttonStyle(GhostButtonStyle(height: 44))
                        .padding(.top, 8)
                }
                RuleEmergencyAccess(refresh: retry).padding(.top, 8)
            }
        }
    }
}
