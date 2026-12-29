import SwiftUI
import FlintCore

/// What the PIN gate may show about protection, so the Emergency Pass and the OS recovery route
/// stay reachable while Flint is locked (ADR-012 §7, PC-50). The PIN protects private content:
/// this shows only whether a block is running, its strictness and end time, and pass status —
/// never session or rule names, apps, sites, categories or history.
struct LockedRecoveryState: Equatable, Sendable {
    enum Running: Equatable, Sendable {
        case none
        /// A session record exists but can't be read: say so rather than "nothing running".
        case unreadable
        case session(tier: BreakLevel, until: Date?)
    }

    var running: Running
    var eligibility: FlintPassEligibility?
    var nextPass: Date?
    var recoveryUntil: Date?
    var timeUncertain: Bool
    var needsApplication: Bool

    static func make(active: FlintActiveSession?, hasRecord: Bool, pass: FlintPassStatus?,
                     nextPass: Date? = nil, recoveryUntil: Date? = nil,
                     timeUncertain: Bool = false, needsApplication: Bool = false,
                     authority: FlintSessionAuthority? = nil, authorityVersion: Int? = nil,
                     authorityUnavailable: Bool = false,
                     now: Date, clock: FlintClock? = nil) -> Self {
        let resolvedClock = clock ?? .system
        let installing = authority.map { !$0.provesIdle && $0.latest?.phase == .installing } ?? false
        let recordUnavailable = authorityUnavailable || installing || FlintSessionAuthority.recordIsUnavailable(
            active,
            recordPresent: hasRecord,
            authority: authority,
            authorityVersion: authorityVersion,
            clock: resolvedClock
        )
        let projected = FlintSessionAuthority.observedProjection(active, authority: authority, clock: resolvedClock)
        let running: Running
        if recordUnavailable {
            running = .unreadable
        } else if let projected, projected.naturalEndObservedAt == nil, projected.isEnforcing(at: now, clock: clock) {
            running = .session(tier: projected.breakLevel, until: clock.flatMap(projected.stableLogicalEnd) ?? projected.endsAt)
        } else {
            running = .none
        }
        return Self(running: running, eligibility: pass?.eligibility, nextPass: nextPass,
                    recoveryUntil: recoveryUntil, timeUncertain: timeUncertain, needsApplication: needsApplication)
    }

    static func current(now: Date = Date()) -> Self {
        let store = FlintGroupStore()
        let status = try? FlintEmergencyPassController().status().get()
        let ledgerRead = FlintProtectionLedger.appGroup()?.peek()
        let ledgerState: FlintLedgerState?
        let authorityUnavailable: Bool
        switch ledgerRead {
        case let .success(state):
            ledgerState = state
            authorityUnavailable = state.version >= 3 && state.sessionAuthority == nil
        case .failure, .none:
            ledgerState = nil
            authorityUnavailable = true
        }
        let rawSession = store?.loadActiveSession()
        let recordPresent = store?.hasActiveSessionRecord() ?? true
        return make(active: rawSession,
                    hasRecord: recordPresent,
                    pass: status?.pass, nextPass: status?.nextAvailableAt,
                    recoveryUntil: status?.recoveryUntil, timeUncertain: status?.timeUncertain ?? false,
                    needsApplication: status?.needsApplication ?? false,
                    authority: ledgerState?.sessionAuthority,
                    authorityVersion: ledgerState?.sessionAuthorityVersion,
                    authorityUnavailable: authorityUnavailable,
                    now: now, clock: .system)
    }

    var canUsePass: Bool {
        eligibility == .available && running != .unreadable && recoveryUntil == nil && !needsApplication
    }

    var headline: String {
        switch running {
        case .none:
            if recoveryUntil != nil { return "Personal protection is suspended for recovery." }
            return canUsePass ? "Personal commitments are active." : "No active focus session is recorded."
        case .unreadable:
            return String(localized: "Flint couldn't read the block that's running, so it keeps it in place.")
        case let .session(tier, nil):
            switch tier {
            case .easy: return String(localized: "An Easy block is running until you end it.")
            case .harder: return String(localized: "A Harder block is running until you end it.")
            case .hardcore: return String(localized: "A Hardcore block is running until you end it.")
            }
        case let .session(tier, until?):
            let time = until.formatted(date: .omitted, time: .shortened)
            switch tier {
            case .easy: return String(localized: "An Easy block is running until \(time).")
            case .harder: return String(localized: "A Harder block is running until \(time).")
            case .hardcore: return String(localized: "A Hardcore block is running until \(time).")
            }
        }
    }

    var passLine: String {
        if needsApplication { return "Saved recovery needs to finish applying" }
        if let recoveryUntil { return "Recovery until \(FlintEmergencyPassStatus.dateText(recoveryUntil))" }
        guard let eligibility, eligibility != .unavailable else { return "Protection state unavailable" }
        if let nextPass {
            return "Next pass: \(FlintEmergencyPassStatus.dateText(nextPass))\(timeUncertain ? " (adjusted estimate after restart or clock change)" : "")"
        }
        return "Emergency Pass: Available"
    }
}

/// The locked gate's recovery sheet: reason, pass status/next eligible time, and the OS route.
struct LockedRecoveryView: View {
    @State private var state = LockedRecoveryState.make(active: nil, hasRecord: true, pass: nil, now: Date())
    @State private var refreshID = UUID()
    @State private var showPass = false
    let onClose: () -> Void

    var body: some View {
        ZStack {
            FlintBrand.ground.ignoresSafeArea()
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    Text("While Flint is locked")
                        .flintTitle(28)
                        .accessibilityAddTraits(.isHeader)

                    FlintCard(radius: 20, padding: EdgeInsets(top: 16, leading: 16, bottom: 16, trailing: 16)) {
                        Text("Current status")
                            .flintEyebrow(FlintBrand.mist)
                        Text(state.headline)
                            .font(FlintFont.text(16, weight: .semibold, relativeTo: .headline))
                            .foregroundStyle(FlintBrand.bone)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.top, 2)
                        Text(state.passLine)
                            .font(FlintFont.text(14, weight: .medium, relativeTo: .subheadline))
                            .foregroundStyle(FlintBrand.emberText)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.top, 4)
                    }

                    Button(state.recoveryUntil == nil ? "Emergency Pass" : "Manage recovery") { showPass = true }
                        .buttonStyle(EmberButtonStyle())

                    FlintCard(radius: 20, padding: EdgeInsets(top: 16, leading: 16, bottom: 16, trailing: 16)) {
                        Text("iOS Settings route")
                            .flintEyebrow(FlintBrand.mist)
                        Text("To lift every Flint block yourself, turn off Flint's access in Settings → Screen Time. Flint can't prevent that, and it doesn't need your PIN.")
                            .flintSecondary(14)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.top, 2)
                    }

                    Button("Back to PIN", action: onClose).buttonStyle(BoneButtonStyle())
                }
                .padding(20)
            }
            .scrollBounceBehaviorBasedOnSizeIfAvailable()
            .accessibilityHidden(showPass)

            if showPass {
                EmergencyPassSheet(
                    onKeep: { showPass = false },
                    onApplied: {
                        refresh()
                        DispatchQueue.main.async {
                            UIAccessibility.post(notification: .announcement, argument: "Protection state updated.")
                        }
                    },
                    redacted: true
                )
            }
        }
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape) { onClose() }
        .onAppear { refresh() }
    }

    private func refresh() {
        let request = UUID(); refreshID = request
        Task {
            let current = await Task.detached(priority: .utility) { LockedRecoveryState.current() }.value
            guard refreshID == request else { return }
            state = current
        }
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
