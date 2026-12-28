import SwiftUI
import FamilyControls
import ManagedSettings
import FlintCore

/// One picked app or site. Tokens are opaque: only Apple's `Label(token)` can show them, and the
/// key is lane B's `FlintProtectionStatus.targetKey(for:)` (the Open Limit encoding).
enum PickedTarget: Hashable, Identifiable {
    case app(ApplicationToken)
    case site(WebDomainToken)

    var key: String {
        switch self {
        case .app(let token): FlintProtectionStatus.targetKey(for: token)
        case .site(let token): FlintProtectionStatus.targetKey(for: token)
        }
    }

    var id: String { key }

    @ViewBuilder var label: some View {
        switch self {
        case .app(let token): Label(token)
        case .site(let token): Label(token)
        }
    }
}

/// "Apps and sites": everything picked in a saved rule, limit or Open Limit, each linking to what
/// covers it today. Categories are listed by their rules, not here — their members are opaque.
struct AppsListView: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var inventory: AppTargetInventory?
    @State private var hasLoaded = false
    @State private var refreshAt: Date?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Text("Apps and sites").flintTitle(28)
                    .accessibilityAddTraits(.isHeader)
                    .padding(.top, 8)
                Text("Choose an app or site to see which rules apply and when each block ends.")
                    .flintSecondary(15)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 8)

                if !hasLoaded {
                    ProgressView().accessibilityLabel("Loading").padding(.top, 24)
                } else if inventory == nil {
                    RuleReadFailureCard(list: .appsAndSites, retry: load)
                        .padding(.top, 24)
                } else if let inventory, inventory.targets.isEmpty {
                    Text(inventory.categoriesPicked ? "Only categories are selected."
                         : "Apps and sites from schedules, limits, cooldowns and running timers appear here.")
                        .flintSecondary(15)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 24)
                } else if let inventory {
                    VStack(spacing: 0) {
                        ForEach(inventory.targets) { target in
                            NavigationLink { AppDetailView(target: target) } label: {
                                HStack(spacing: 14) {
                                    if dynamicTypeSize.isAccessibilitySize {
                                        VStack(alignment: .leading, spacing: 8) {
                                            FlintAppTile(target: target, size: 40)
                                                .accessibilityHidden(true)
                                            target.label
                                                .labelStyle(.titleOnly)
                                                .font(FlintFont.text(15, weight: .semibold))
                                                .foregroundStyle(FlintBrand.bone)
                                                .multilineTextAlignment(.leading)
                                                .fixedSize(horizontal: false, vertical: true)
                                                .frame(maxWidth: .infinity, alignment: .leading)
                                        }
                                        .padding(.vertical, 10)
                                    } else {
                                        FlintAppTile(target: target, size: 40)
                                            .accessibilityHidden(true)
                                        target.label
                                            .labelStyle(.titleOnly)
                                            .font(FlintFont.text(15, weight: .semibold))
                                            .foregroundStyle(FlintBrand.bone)
                                            .multilineTextAlignment(.leading)
                                            .fixedSize(horizontal: false, vertical: true)
                                        Spacer(minLength: 8)
                                    }
                                    FlintChevron()
                                }
                                .frame(minHeight: 58)
                                .overlay(alignment: .bottom) { FlintHairline(opacity: 0.07) }
                                .contentShape(Rectangle())
                                .accessibilityElement(children: .combine)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .overlay(alignment: .top) { FlintHairline() }
                    .padding(.top, 20)
                }
                if inventory?.categoriesPicked == true {
                    Text("iOS keeps the apps inside a category private. Flint can only list apps and sites you picked individually.")
                        .flintSecondary()
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 14)
                }
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 24)
        }
        .background(FlintGroundBackground())
        .flintTabBarInset()
        .navigationBarTitleDisplayMode(.inline)
        .modifier(AppProtectionRefresh(deadline: refreshAt, reload: load))
    }

    private func load() {
        let coverage = AppDetailLoader.coverage()
        inventory = coverage.flatMap(AppTargetInventory.init)
        refreshAt = coverage.flatMap(AppDetailLoader.refreshDate)
        hasLoaded = true
    }
}

/// Sorted only in memory to keep VoiceOver and navigation stable across refreshes.
struct AppTargetInventory {
    let targets: [PickedTarget]
    let categoriesPicked: Bool

    init?(_ coverage: FlintProtectionStatus.CoverageInputs) {
        guard let selections = coverage.pickedSelectionsIfAvailable() else { return nil }
        let picked = FlintSelectionUnion.uniqueSummary(from: selections)
        let indexed = picked.targets.map { (key: $0.key, target: $0) }
        guard Set(indexed.map(\.key)).count == indexed.count else { return nil }
        targets = indexed.sorted { $0.key < $1.key }.map(\.target)
        categoriesPicked = selections.contains { !$0.categoryTokens.isEmpty }
    }
}
