import SwiftUI
import FlintCore

@MainActor
protocol RuleReadSource: ObservableObject {
    var readFailed: Bool { get }
}

enum SavedRuleList: String, CaseIterable {
    case schedules = "Schedules"
    case cooldowns = "Cooldowns"
    case delayedBlock = "Delayed block"
    case timeLimits = "Time limits"
    case openLimits = "Open limits"
    case groups = "Groups"
    case appsAndSites = "Apps and sites"

    var failureTitle: String { "\(rawValue) unavailable" }
    var retryLabel: String {
        self == .delayedBlock ? "Check delayed block again" : "Reload saved \(rawValue.lowercased())"
    }
    var explanation: String {
        if self == .delayedBlock {
            return "Flint couldn’t confirm the timer or its release. The block may still be active."
        }
        return "Flint can’t read your saved \(rawValue.lowercased()). Blocks may still be active."
    }
}

struct RuleReadFailureCard: View {
    let list: SavedRuleList
    let retry: () -> Void

    var body: some View {
        FlintCard(radius: 20, padding: EdgeInsets(top: 16, leading: 16, bottom: 16, trailing: 16)) {
            Label(list.failureTitle, systemImage: "exclamationmark.triangle")
                .font(FlintFont.text(16, weight: .semibold, relativeTo: .headline))
                .foregroundStyle(FlintBrand.emberText)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            Text(list.explanation)
                .flintSecondary(14)
                .fixedSize(horizontal: false, vertical: true)
            Button("Try again", action: retry)
                .buttonStyle(GhostButtonStyle(height: 44))
                .accessibilityLabel(list.retryLabel)
                .padding(.top, 8)
            RuleEmergencyAccess(refresh: retry).padding(.top, 8)
        }
    }
}

/// Observe the model inside the sheet so a failed read keeps the same editor and draft alive.
struct RuleEditorReadGuard<Model: RuleReadSource>: ViewModifier {
    @ObservedObject var vm: Model
    let list: SavedRuleList
    let retry: () -> Void
    @Environment(\.dismiss) private var dismiss

    func body(content: Content) -> some View {
        content
            .disabled(vm.readFailed)
            .accessibilityHidden(vm.readFailed)
            .interactiveDismissDisabled(vm.readFailed)
            .overlay {
                if vm.readFailed {
                    ScrollView {
                        VStack(spacing: 12) {
                            RuleReadFailureCard(list: list, retry: retry)
                            Button("Close without saving", role: .destructive) { dismiss() }
                                .frame(minHeight: 44)
                        }
                        .padding(20)
                    }
                    .background(FlintBrand.ground.ignoresSafeArea())
                }
            }
    }
}

/// A link to an existing rule may only open the current record with that identity.
/// A deleted rule must never fall back to creating a replacement.
enum DailyLimitDestination: Equatable {
    case list
    case create
    case edit(String)

    func resolve(in rules: [FlintLimitRule]?) -> DailyLimitDestination? {
        guard let rules else { return nil }
        if case let .edit(id) = self, !rules.contains(where: { $0.id == id }) { return .list }
        return self
    }
}

/// Give long names and large type their own line when the daily budget no longer fits.
struct DailyLimitHeading: View {
    let name: String
    let budget: String
    let enabled: Bool
    @Environment(\.dynamicTypeSize) private var size

    var body: some View {
        ViewThatFits(in: .horizontal) {
            if !size.isAccessibilitySize {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    title.fixedSize()
                    pill.fixedSize()
                }
            }
            VStack(alignment: .leading, spacing: 6) {
                title
                pill
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var title: some View {
        Text(name)
            .font(FlintFont.text(16, weight: .semibold, relativeTo: .headline))
            .foregroundStyle(enabled ? FlintBrand.bone : FlintBrand.faint)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var pill: some View {
        FlintStatusPill(text: budget, style: enabled ? .ember : .quiet)
    }
}
