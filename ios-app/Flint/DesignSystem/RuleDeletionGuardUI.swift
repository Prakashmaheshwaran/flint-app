import SwiftUI
import FlintCore

/// Notification posted from any rule/group deletion guard sheet to open You -> Emergency Pass
/// without spending a pass on tap.
extension Notification.Name {
    static let flintOpenEmergencyPass = Notification.Name("app.flint.openEmergencyPass")
}

/// Pure display item representing one active protection cause blocking rule/group deletion.
struct RuleDeletionBlockerItem: Equatable, Hashable, Identifiable, Sendable {
    let id: String
    let name: String
    let phase: String
    let endsAt: Date?
    let isOpenEnded: Bool

    init(id: String, name: String, phase: String, endsAt: Date?, isOpenEnded: Bool) {
        self.id = id
        self.name = name
        self.phase = phase
        self.endsAt = endsAt
        self.isOpenEnded = isOpenEnded
    }

    init(from blocker: FlintDeletionBlocker) {
        self.id = blocker.id
        self.name = blocker.name
        self.phase = blocker.phase
        self.endsAt = blocker.endsAt
        self.isOpenEnded = blocker.isOpenEnded
    }

    var displayLine: String {
        let trimmed = FlintDisplayText.trimmedName(name, fallback: "Protection")
        return "\(trimmed) · \(phase)"
    }
}

/// Pure presentation state for the shared rule/group deletion guard row and explanation sheet.
struct RuleDeletionGuardPresentation: Equatable, Sendable {
    enum Status: Equatable, Sendable {
        case allowed
        case blocked(blockers: [RuleDeletionBlockerItem], nextOpportunity: Date?, hasOpenEnded: Bool)
        case unavailable

        init(from state: FlintDeletionGuardState) {
            switch state {
            case .allowed:
                self = .allowed
            case .unavailable:
                self = .unavailable
            case let .blocked(blockers, nextOpportunity, hasOpenEnded):
                self = Self.blocked(from: blockers, nextOpportunity: nextOpportunity, hasOpenEnded: hasOpenEnded)
            }
        }

        static func blocked(
            from blockers: [FlintDeletionBlocker],
            nextOpportunity: Date?,
            hasOpenEnded: Bool
        ) -> Self {
            let items = blockers.map(RuleDeletionBlockerItem.init(from:))
            let latestFinite = nextOpportunity ?? items.compactMap(\.endsAt).max()
            return .blocked(
                blockers: items,
                nextOpportunity: latestFinite,
                hasOpenEnded: hasOpenEnded || items.contains(where: \.isOpenEnded)
            )
        }
    }

    let itemName: String
    let itemType: String
    let stableID: String
    let status: Status
    /// Optional override for Sleep / Morning Assist off toggles that would remove a window.
    let customHeading: String?
    let customLead: String?

    init(
        itemName: String,
        itemType: String,
        stableID: String,
        status: Status,
        customHeading: String? = nil,
        customLead: String? = nil
    ) {
        self.itemName = FlintDisplayText.trimmedName(itemName, fallback: "Item")
        self.itemType = itemType
        self.stableID = stableID
        self.status = status
        self.customHeading = customHeading
        self.customLead = customLead
    }

    var isAllowed: Bool { status == .allowed }
    var rowIdentifier: String { "delete.\(itemType).\(stableID)" }

    var actionLabel: String {
        isAllowed ? "Delete \(itemName)" : "Why can’t I delete \(itemName)?"
    }

    var heading: String {
        customHeading ?? "Can’t delete \(itemName)"
    }

    var reasonText: String { reasonText(during: .unavailable) }

    /// Recovery can explain a refused deletion. It can never authorize one.
    func reasonText(during recovery: RuleRecoveryStatus?) -> String {
        let explanation: String
        switch status {
        case .allowed:
            return ""
        case .blocked:
            explanation = "Rules and groups can’t be deleted while protection is active."
        case .unavailable:
            switch recovery {
            case nil:
                explanation = "Checking Emergency Pass status. Nothing was deleted."
            case .paused:
                explanation = "You can’t delete rules or groups during Emergency Pass recovery."
                    + " Check again after recovery ends."
            case .applying:
                explanation = "Emergency Pass recovery needs to finish."
                    + " Open Emergency Pass to check its progress. Nothing was deleted."
            case .enforcing, .unavailable:
                explanation = "Flint can’t check protection right now. Nothing was deleted."
                    + " Try again when protection is available."
            }
        }
        guard let customLead, !customLead.isEmpty else { return explanation }
        return "\(customLead) \(explanation)"
    }

    var blockers: [RuleDeletionBlockerItem] {
        if case let .blocked(items, _, _) = status { return items }
        return []
    }

    var nextOpportunityText: String? {
        switch status {
        case .allowed, .unavailable:
            return nil
        case let .blocked(_, nextOpportunity, hasOpenEnded):
            if hasOpenEnded, let nextOpportunity {
                return "Try again once the focus session has ended and \(Self.dayTime(nextOpportunity)) has passed."
            }
            if hasOpenEnded {
                return "Try again after the active focus session ends."
            }
            if let nextOpportunity {
                return "Try again after \(Self.dayTime(nextOpportunity)). Nothing will be deleted automatically."
            }
            return "Try again once active protection ends. Nothing will be deleted automatically."
        }
    }

    var inlineSubtitle: String? {
        switch status {
        case .allowed:
            return nil
        case .unavailable:
            return "Deletion unavailable. Tap for details."
        case .blocked:
            if let next = nextOpportunityText { return next }
            return "Protection is active. Tap for details."
        }
    }

    static func dayTime(_ date: Date) -> String {
        date.formatted(date: .abbreviated, time: .shortened)
    }

    static func passSummary(from status: FlintEmergencyPassStatus?) -> String {
        guard let status else { return "Check availability in You → Emergency Pass." }
        return status.label
    }

    static func recheckAnnouncement(for status: Status, recovery: RuleRecoveryStatus?) -> String {
        switch status {
        case .allowed:
            return "Status updated. Deletion is now allowed."
        case .blocked:
            return "Status updated. Deletion is still blocked while protection is active."
        case .unavailable:
            switch recovery {
            case .paused:
                return "Status updated. Deletion is unavailable during Emergency Pass recovery."
            case .applying:
                return "Status updated. Emergency Pass recovery still needs to finish."
            case nil, .enforcing, .unavailable:
                return "Status updated. Protection status is still unavailable."
            }
        }
    }
}

/// Shared tappable delete row placed in editors: shows destructive delete when allowed, or
/// inline lock + reason + next opportunity opening the shared explanation sheet when blocked.
struct RuleDeletionActionRow: View {
    let presentation: RuleDeletionGuardPresentation
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .center, spacing: 10) {
                    Image(systemName: presentation.isAllowed ? "trash" : "lock.fill")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(presentation.isAllowed ? FlintBrand.danger : FlintBrand.emberText)
                        .accessibilityHidden(true)
                    Text(presentation.actionLabel)
                        .font(FlintFont.text(15, weight: .semibold, relativeTo: .headline))
                        .foregroundStyle(presentation.isAllowed ? FlintBrand.danger : FlintBrand.bone)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    if !presentation.isAllowed {
                        FlintChevron()
                    }
                }
                if let subtitle = presentation.inlineSubtitle {
                    Text(subtitle)
                        .font(FlintFont.text(12, relativeTo: .caption))
                        .foregroundStyle(FlintBrand.mist)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(EdgeInsets(top: 14, leading: 16, bottom: 14, trailing: 16))
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(FlintBrand.card))
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(presentation.isAllowed ? FlintBrand.danger.opacity(0.45) : FlintBrand.border)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(presentation.rowIdentifier)
        .accessibilityLabel(presentation.isAllowed
            ? presentation.actionLabel
            : "\(presentation.actionLabel), \(presentation.inlineSubtitle ?? presentation.reasonText)")
    }
}

/// Shared explanation content usable either inside its own sheet or embedded inside `RuleMutationSheet`.
/// Never queues or auto-deletes on check again, and never spends Emergency Pass on tap.
struct RuleDeletionGuardContent: View {
    let presentation: RuleDeletionGuardPresentation
    let passSummary: String
    let onCheckAgain: () -> Void
    let onEmergencyPass: () -> Void
    let onBack: () -> Void
    var recovery: RuleRecoveryStatus? = .unavailable

    @AccessibilityFocusState private var reasonFocused: Bool
    @State private var didFocusReason = false

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 8) {
                    Text(presentation.heading)
                        .flintTitle(22)
                        .accessibilityAddTraits(.isHeader)
                    Text(presentation.reasonText(during: recovery))
                        .font(FlintFont.text(15, relativeTo: .body))
                        .foregroundStyle(FlintBrand.mist)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("ruleDeletionGuard.reason")
                        .accessibilityFocused($reasonFocused)
                }

                if !presentation.blockers.isEmpty {
                    FlintCard(radius: 18, padding: EdgeInsets(top: 14, leading: 16, bottom: 14, trailing: 16)) {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Active protection")
                                .font(FlintFont.text(13, weight: .semibold, relativeTo: .subheadline))
                                .foregroundStyle(FlintBrand.emberText)
                                .accessibilityAddTraits(.isHeader)
                            ForEach(presentation.blockers) { blocker in
                                HStack(alignment: .top, spacing: 8) {
                                    Image(systemName: "lock.fill")
                                        .font(.system(size: 12, weight: .semibold))
                                        .foregroundStyle(FlintBrand.emberText)
                                        .padding(.top, 3)
                                        .accessibilityHidden(true)
                                    Text(blocker.displayLine)
                                        .font(FlintFont.text(14, weight: .medium, relativeTo: .subheadline))
                                        .foregroundStyle(FlintBrand.bone)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                        }
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier("ruleDeletionGuard.blockers")
                    }
                }

                if let nextText = presentation.nextOpportunityText {
                    FlintCard(radius: 18, padding: EdgeInsets(top: 14, leading: 16, bottom: 14, trailing: 16)) {
                        Text(nextText)
                            .font(FlintFont.text(14, relativeTo: .subheadline))
                            .foregroundStyle(FlintBrand.bone)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("ruleDeletionGuard.nextOpportunity")
                    }
                }

                VStack(alignment: .leading, spacing: 12) {
                    Button(action: onCheckAgain) {
                        Text("Check again")
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(GhostButtonStyle(tint: FlintBrand.bone, height: 48))
                    .accessibilityIdentifier("ruleDeletionGuard.checkAgain")

                    Button(action: onEmergencyPass) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Emergency Pass")
                                .font(FlintFont.text(15, weight: .semibold, relativeTo: .headline))
                                .foregroundStyle(FlintBrand.emberText)
                            Text(passSummary)
                                .font(FlintFont.text(12, relativeTo: .caption))
                                .foregroundStyle(FlintBrand.mist)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(FlintBrand.card))
                        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(FlintBrand.emberText.opacity(0.45)))
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("ruleDeletionGuard.emergencyPass")
                    .accessibilityLabel("Emergency Pass, \(passSummary)")
                    .accessibilityHint("Opens Emergency Pass in You without using a pass")

                    Button(action: onBack) {
                        Text("Back")
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(GhostButtonStyle(tint: FlintBrand.mist, height: 48))
                }
                .padding(.top, 4)
            }
            .padding(.horizontal, 20)
            .padding(.top, 20)
            .padding(.bottom, 32)
        }
        .background(FlintBrand.ground.ignoresSafeArea())
        .onAppear {
            guard !didFocusReason else { return }
            didFocusReason = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                reasonFocused = true
            }
        }
    }
}

/// Standalone sheet presenting `RuleDeletionGuardContent` with live Emergency Pass availability read
/// and automatic refresh on foreground/reconciliation without ever auto-deleting.
struct RuleDeletionGuardSheet: View {
    let presentation: RuleDeletionGuardPresentation
    let onCheckAgain: () -> Void
    let onOpenEmergencyPass: () -> Void
    let onDismiss: () -> Void

    @Environment(\.scenePhase) private var scenePhase
    @State private var refreshID = UUID()
    @State private var passRead: Result<FlintEmergencyPassStatus, FlintEmergencyPassError>?
    @State private var pendingCheckAnnouncement = false

    var body: some View {
        let status = try? passRead?.get()
        NavigationStack {
            RuleDeletionGuardContent(
                presentation: presentation,
                passSummary: passRead == nil ? "Checking…" : RuleDeletionGuardPresentation.passSummary(from: status),
                onCheckAgain: {
                    pendingCheckAnnouncement = true
                    refreshPass()
                    onCheckAgain()
                },
                onEmergencyPass: {
                    onDismiss()
                    onOpenEmergencyPass()
                    NotificationCenter.default.post(name: .flintOpenEmergencyPass, object: nil)
                },
                onBack: onDismiss,
                recovery: passRead == nil ? nil : RuleRecoveryStatus(status)
            )
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Back", action: onDismiss)
                }
            }
        }
        .task(id: refreshID) { [request = refreshID] in
            let result = await FlintEmergencyPassController.displayStatus()
            guard !Task.isCancelled, request == refreshID else { return }
            passRead = result
            if pendingCheckAnnouncement {
                pendingCheckAnnouncement = false
                let recovery = RuleRecoveryStatus(try? result.get())
                UIAccessibility.post(
                    notification: .announcement,
                    argument: RuleDeletionGuardPresentation.recheckAnnouncement(
                        for: presentation.status,
                        recovery: recovery
                    )
                )
            }
        }
        .onChange(of: presentation.status) { nextStatus in
            if pendingCheckAnnouncement && nextStatus == .allowed {
                pendingCheckAnnouncement = false
                UIAccessibility.post(
                    notification: .announcement,
                    argument: RuleDeletionGuardPresentation.recheckAnnouncement(
                        for: .allowed,
                        recovery: nil
                    )
                )
            }
        }
        .onChange(of: scenePhase) { phase in
            if phase == .active {
                refreshPass()
                onCheckAgain()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .flintProtectionReconciled)) { _ in
            refreshPass()
            onCheckAgain()
        }
    }

    private func refreshPass() {
        passRead = nil
        refreshID = UUID()
    }
}

/// Evaluates `FlintRuleDeletionGuard` off the main thread for live editor rows and sheet re-checks.
/// Never caches authorization for commit: mutations still re-validate under lock in `FlintCore`.
@MainActor
final class RuleDeletionGuardMonitor: ObservableObject {
    @Published private(set) var status: RuleDeletionGuardPresentation.Status = .unavailable
    private var generation = 0

    func refresh() {
        refresh { FlintRuleDeletionGuard.evaluate() }
    }

    @discardableResult
    func refresh(using evaluate: @escaping @Sendable () -> FlintDeletionGuardState) -> Task<Void, Never> {
        generation += 1
        let token = generation
        return Task {
            let evaluated = await Task.detached(priority: .userInitiated, operation: evaluate).value
            guard token == generation else { return }
            status = RuleDeletionGuardPresentation.Status(from: evaluated)
        }
    }

    func applyBlocked(
        blockers: [FlintDeletionBlocker],
        nextOpportunity: Date?,
        hasOpenEnded: Bool
    ) {
        // A commit-time refusal supersedes any editor read still in flight.
        generation += 1
        status = .blocked(from: blockers, nextOpportunity: nextOpportunity, hasOpenEnded: hasOpenEnded)
    }

    func presentation(
        itemName: String,
        itemType: String,
        stableID: String,
        customHeading: String? = nil,
        customLead: String? = nil
    ) -> RuleDeletionGuardPresentation {
        RuleDeletionGuardPresentation(
            itemName: itemName,
            itemType: itemType,
            stableID: stableID,
            status: status,
            customHeading: customHeading,
            customLead: customLead
        )
    }
}
