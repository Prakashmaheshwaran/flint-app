import FamilyControls
import FlintCore
import SwiftUI

/// A copy into a draft. No group link, store write, or rule mutation is made here.
struct RuleGroupDraft: Identifiable {
    let id = UUID()
    let original: FamilyActivitySelection
    let context: FlintSelectionContext

    var replacing: Bool {
        !original.applicationTokens.isEmpty || !original.categoryTokens.isEmpty || !original.webDomainTokens.isEmpty
    }

    enum Problem: Error, Equatable {
        case unavailable, changed, draftChanged, notEditable, allowAppsOnly, singleTargetsOnly
        case invalid(FlintSelectionIssue, FlintSelectionContext)

        var message: String {
            switch self {
            case .unavailable: "Saved groups are unavailable. Your selection is unchanged."
            case .changed: "That group changed or was removed. Check the refreshed list before choosing again."
            case .draftChanged: "The rule changed while this list was open. Close the list and review your selection."
            case .notEditable: "You can’t edit this rule right now. Your selection is unchanged."
            case .allowAppsOnly: "Choose individual apps only. This group includes a category or website."
            case .singleTargetsOnly: "Choose individual apps or websites. Categories can’t use open credits."
            case let .invalid(issue, context): issue.message(for: context)
            }
        }
    }

    func problem(for group: FlintAppGroup) -> Problem? {
        let choice = group.selection
        if context == .allowList && (!choice.categoryTokens.isEmpty || !choice.webDomainTokens.isEmpty) {
            return .allowAppsOnly
        }
        if context == .openLimit && !choice.categoryTokens.isEmpty { return .singleTargetsOnly }
        return FlintSelectionValidation.issue(for: choice, context: context).map { .invalid($0, context) }
    }

    /// Check the exact version and the destination again at the point of confirmation.
    func copy(_ expected: FlintAppGroup, current: FamilyActivitySelection, mode: FlintSelectionContext,
              editable: Bool, reloading: () -> [FlintAppGroup]?) -> Result<FamilyActivitySelection, Problem> {
        guard editable else { return .failure(.notEditable) }
        guard original == current, mode == context else { return .failure(.draftChanged) }
        guard let groups = reloading() else { return .failure(.unavailable) }
        guard !expected.id.isEmpty, groups.filter({ $0.id == expected.id }) == [expected] else {
            return .failure(.changed)
        }
        if let problem = problem(for: expected) { return .failure(problem) }
        return .success(expected.selection)
    }
}

struct SavedRuleGroup: View {
    @Binding var selection: FamilyActivitySelection
    var context: FlintSelectionContext = .blockList
    @Environment(\.isEnabled) private var isEnabled
    @State private var draft: RuleGroupDraft?

    var body: some View {
        Button {
            draft = RuleGroupDraft(original: selection, context: context)
        } label: {
            Label("Use a saved group", systemImage: "square.stack")
                .font(FlintFont.text(15, weight: .semibold, relativeTo: .subheadline))
                .foregroundStyle(isEnabled ? FlintBrand.emberText : FlintBrand.faint)
                .fixedSize(horizontal: false, vertical: true)
                .frame(minHeight: 44, alignment: .leading)
                .padding(.horizontal, 4)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint("Review a group before copying it into this rule.")
        .sheet(item: $draft) { snapshot in
            SavedRuleGroupList(draft: snapshot, selection: $selection, context: context, editable: isEnabled)
        }
    }
}

private struct SavedRuleGroupList: View {
    let draft: RuleGroupDraft
    @Binding var selection: FamilyActivitySelection
    let context: FlintSelectionContext
    let editable: Bool
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var groups: [FlintAppGroup]?
    @State private var choice: FlintAppGroup?
    @State private var error: RuleGroupDraft.Problem?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if let groups, !groups.isEmpty {
                        RuleGroupIntroduction(context: draft.context)
                        ForEach(groups) { group in
                            groupCard(group)
                        }
                    } else if groups == nil {
                        RuleReadFailureCard(list: .groups, retry: refresh)
                        Text("Your selection is unchanged.")
                            .flintSecondary(14)
                            .fixedSize(horizontal: false, vertical: true)
                    } else {
                        Text("No saved groups yet").flintTitle(24)
                        Text("In Start focus, choose apps and tap Save as group. You can reuse the same group in schedules, limits and cooldowns.")
                            .flintSecondary(16)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(18)
            }
            .refreshable { refresh() }
            .background(FlintGroundBackground(fadeHeight: 200, glow: 0.10))
            .navigationTitle("Saved groups")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }.foregroundStyle(FlintBrand.emberText)
                }
            }
            .alert("Selection unchanged", isPresented: Binding(
                get: { error != nil }, set: { if !$0 { error = nil } }
            )) {
                Button("OK") { error = nil }
            } message: {
                Text(error?.message ?? "")
            }
        }
        .onAppear(perform: refresh)
        .onChange(of: scenePhase) { if $0 == .active { refresh() } }
    }

    private func groupCard(_ group: FlintAppGroup) -> some View {
        let problem = draft.problem(for: group)
        let selected = choice == group && problem == nil
        let tokens = group.selection
        let counts = SelectionCounts(apps: tokens.applicationTokens.count, categories: tokens.categoryTokens.count,
                                     sites: tokens.webDomainTokens.count)
        return FlintCard {
            Button { choice = selected ? nil : group } label: {
                RuleGroupLabel(name: FlintDisplayText.trimmedName(group.name, fallback: "Group"),
                               counts: counts, problem: problem, selected: selected)
            }
            .buttonStyle(.plain)
            .disabled(problem != nil || !editable)
            .accessibilityAddTraits(selected ? .isSelected : [])
            .accessibilityHint(problem == nil && !selected ? "Select to review before copying." : "")
            if selected {
                if !tokens.flintPickedTargets.isEmpty {
                    FlintAppIconStack(targets: tokens.flintPickedTargets, size: 32, border: FlintBrand.card,
                                      limit: 4, totalCount: counts.total)
                        .padding(.top, 4)
                }
                RuleGroupConfirmation(replacing: draft.replacing) { confirm(group) }
                    .disabled(!editable)
            }
        }
    }

    private func refresh() {
        groups = FlintSavedGroupReader.loadIfAvailable()
        if let choice, groups?.contains(choice) != true { self.choice = nil }
    }

    private func confirm(_ group: FlintAppGroup) {
        switch draft.copy(group, current: selection, mode: context, editable: editable,
                          reloading: { FlintSavedGroupReader.loadIfAvailable() }) {
        case let .success(value):
            selection = value
            dismiss()
        case let .failure(problem):
            choice = nil
            refresh()
            error = problem
        }
    }
}

struct RuleGroupIntroduction: View {
    let context: FlintSelectionContext

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(context == .allowList ? "Apps to keep open" : "Choose a group")
                .flintTitle(26)
                .accessibilityAddTraits(.isHeader)
            if context == .allowList {
                Text("Include essentials like Phone and Messages. Other apps can be blocked.")
                    .flintSecondary(15)
            }
            Text("You’ll get a copy. Later group edits won’t affect this rule.")
                .flintSecondary(15)
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

struct RuleGroupConfirmation: View {
    let replacing: Bool
    let action: () -> Void

    var body: some View {
        Button(replacing ? "Replace selection" : "Copy to rule", action: action)
            .buttonStyle(GhostButtonStyle(tint: FlintBrand.emberText))
            .accessibilityHint("Updates this draft. Save the rule to apply the change.")
            .padding(.top, 8)
    }
}

struct RuleGroupLabel: View {
    let name: String
    let counts: SelectionCounts
    let problem: RuleGroupDraft.Problem?
    let selected: Bool
    @ScaledMetric(relativeTo: .title3) private var iconSize: CGFloat = 21

    static func statusSymbol(problem: RuleGroupDraft.Problem?, selected: Bool) -> String {
        if problem != nil { return "exclamationmark.circle" }
        return selected ? "circle.inset.filled" : "circle"
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(name)
                    .font(FlintFont.text(15, weight: .semibold))
                    .foregroundStyle(problem == nil ? FlintBrand.bone : FlintBrand.mist)
                if counts.total > 0 { Text(counts.summary).flintSecondary(14) }
                if let problem {
                    Text(problem.message)
                        .font(FlintFont.text(14, relativeTo: .subheadline))
                        .foregroundStyle(FlintBrand.emberText)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Image(systemName: Self.statusSymbol(problem: problem, selected: selected))
                .font(.system(size: min(iconSize, 36), weight: .medium))
                .foregroundStyle(problem == nil && selected ? FlintBrand.emberText : FlintBrand.mist)
                .accessibilityHidden(true)
        }
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([name, counts.spokenSummary, problem?.message ?? ""].filter { !$0.isEmpty }.joined(separator: ", "))
        .accessibilityValue(problem == nil && selected ? "Selected to review" : "")
    }
}
