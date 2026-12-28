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

    func resolved(at now: Date = Date()) -> Self {
        if case let .paused(end) = self, !(end > now && end <= .distantFuture) {
            return .unavailable
        }
        return self
    }

    static func resolved(_ recovery: Self?, at now: Date = Date()) -> Self? {
        recovery?.resolved(at: now)
    }

    var message: String? {
        switch self {
        case .enforcing: return nil
        case let .paused(end): return "Emergency Pass paused protection until \(FlintEmergencyPassStatus.dateText(end))."
        case .applying: return "Recovery needs to finish. Some blocks may still be active."
        case .unavailable: return "Flint can’t verify recovery right now. Blocks may still be active."
        }
    }

    static func message(for recovery: Self?) -> String? {
        guard let recovery else { return "Checking Emergency Pass status…" }
        return recovery.message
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

    static func caption(_ registration: FlintRuleProtectionStatus, during recovery: Self?) -> String {
        if registration == .off { return registration.label }
        guard let recovery else {
            return registration == .registered
                ? "Checking recovery status"
                : "Checking recovery status · \(registration.label)"
        }
        return recovery.caption(registration)
    }

    func headline(healthy: Bool) -> String {
        switch self {
        case .enforcing: return healthy ? "Protection is healthy" : "Protection needs attention"
        case .paused: return healthy ? "Protection paused for recovery" : "Recovery active · Needs attention"
        case .applying: return "Recovery needs to finish"
        case .unavailable: return "Protection state unavailable"
        }
    }

    static func headline(during recovery: Self?, healthy: Bool) -> String {
        guard let recovery else {
            return healthy ? "Checking protection status" : "Checking status · Needs attention"
        }
        return recovery.headline(healthy: healthy)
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

    static func background(during recovery: Self?, healthy: Bool, checked: Bool, stale: Bool) -> String {
        guard let recovery else {
            if !checked { return "Not checked" }
            if stale { return "Check needed" }
            return healthy ? "Checking…" : "Needs attention"
        }
        return recovery.background(healthy: healthy, checked: checked, stale: stale)
    }

    static func showsWarningChrome(during recovery: Self?, healthy: Bool) -> Bool {
        guard let recovery else { return !healthy }
        return !(healthy && recovery == .enforcing)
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

/// Tracks in-flight Emergency Pass status refreshes and manual "Check protection" runs so
/// stale responses never overwrite newer state and progress stays active until the latest
/// response completes.
struct EmergencyPassRefreshState: Equatable {
    private(set) var requestID = UUID()
    private(set) var isCheckingPass = true
    private(set) var isRechecking = false
    private(set) var awaitingRecheckCompletion = false
    private(set) var status: FlintEmergencyPassStatus?

    var isCheckInProgress: Bool { isRechecking || isCheckingPass }
    var showsRecheckProgress: Bool { awaitingRecheckCompletion }

    mutating func beginRefresh() -> UUID {
        let id = UUID()
        requestID = id
        isCheckingPass = true
        status = nil
        return id
    }

    @discardableResult
    mutating func finishRefresh(_ status: FlintEmergencyPassStatus?, id: UUID) -> Bool {
        guard requestID == id else { return false }
        self.status = status
        isCheckingPass = false
        if !isRechecking {
            awaitingRecheckCompletion = false
        }
        return true
    }

    mutating func beginRecheck() -> Bool {
        guard !isRechecking else { return false }
        isRechecking = true
        awaitingRecheckCompletion = true
        return true
    }

    mutating func finishRecheck() {
        isRechecking = false
        if !isCheckingPass {
            awaitingRecheckCompletion = false
        }
    }

    func recovery(at now: Date = Date()) -> RuleRecoveryStatus? {
        isCheckingPass ? nil : RuleRecoveryStatus(status, now: now)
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
    let recovery: RuleRecoveryStatus?
    let retry: () -> Void

    var body: some View {
        if let message = RuleRecoveryStatus.message(for: recovery) {
            FlintCard(radius: 20, padding: EdgeInsets(top: 16, leading: 16, bottom: 16, trailing: 16)) {
                Text(message)
                    .font(FlintFont.text(15, weight: .semibold, relativeTo: .headline))
                    .foregroundStyle(recovery == nil ? FlintBrand.mist : FlintBrand.bone)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                if let recovery, recovery.deadline == nil {
                    Button("Check again", action: retry)
                        .buttonStyle(GhostButtonStyle(height: 44))
                        .padding(.top, 8)
                }
                RuleEmergencyAccess(refresh: retry).padding(.top, 8)
            }
        }
    }
}
