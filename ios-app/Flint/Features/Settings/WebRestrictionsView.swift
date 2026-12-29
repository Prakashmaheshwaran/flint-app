import SwiftUI
import UIKit
import FlintCore

/// Drafts changes, gates weakening across active causes, then reconciles an approved save.
struct WebRestrictionsView: View {
    static let safariOnlyDisclosure = "This filter applies only to Safari. Other browsers are not filtered."
    static let safariCouplingDisclosure = "Blocking an app on iOS can also block its matching website in Safari even when no websites are listed here, and Flint can’t override Apple’s Screen Time coupling."
    static let savingBannerText = "Saving website rules…"
    static let deletionBlockedActionTitle = "Why can’t I change blocked sites?"

    @State private var restrictions: FlintWebRestrictions
    @State private var savedConfig: FlintWebRestrictions?
    @State private var readState = FlintWebRestrictionRead.busy
    @State private var isReading = false
    @State private var isSaving = false
    @State private var needsChildRecovery = false
    @State private var outcome: FlintWebRestrictionEditor.Outcome?
    @State private var requestID = UUID().uuidString
    @State private var blockedDeletion: RuleDeletionGuardPresentation?

    init() {
        _restrictions = State(initialValue: .default)
        _savedConfig = State(initialValue: nil)
    }

    init(initialRestrictions: FlintWebRestrictions) {
        _restrictions = State(initialValue: initialRestrictions)
        _savedConfig = State(initialValue: initialRestrictions)
        _readState = State(initialValue: .available(initialRestrictions))
    }

    var body: some View {
        Form {
            if isSaving {
                Section {
                    HStack(spacing: 10) {
                        ProgressView()
                            .controlSize(.small)
                            .accessibilityHidden(true)
                        Text(Self.savingBannerText)
                            .font(FlintFont.text(13, weight: .medium, relativeTo: .footnote))
                            .foregroundStyle(FlintBrand.mist)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("webRestrictions.saving")
                }
            }
            if readState == .busy {
                Section {
                    if isReading {
                        HStack(spacing: 10) {
                            ProgressView()
                                .controlSize(.small)
                                .accessibilityHidden(true)
                            Text("Loading website rules…")
                                .foregroundStyle(FlintBrand.mist)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .accessibilityElement(children: .combine)
                    } else {
                        Label("Website rules are busy. Try again shortly.", systemImage: "exclamationmark.triangle")
                            .foregroundStyle(FlintBrand.danger)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Button("Try again") { Task { await refresh(resetDraft: savedConfig == nil) } }
                        .disabled(isReading)
                }
            } else if readState == .unavailable {
                Section {
                    Label(
                        "Saved website rules are unavailable. Existing restrictions are preserved. Rebuild a draft below; saving it must respect every running commitment.",
                        systemImage: "exclamationmark.triangle"
                    )
                    .foregroundStyle(FlintBrand.danger)
                    .fixedSize(horizontal: false, vertical: true)
                    Button("Try again") { Task { await refresh(resetDraft: false) } }
                }
            } else if needsChildRecovery {
                Section {
                    Label(
                        "Some running website rules need recovery. Existing restrictions are preserved; restoring them must respect every running commitment.",
                        systemImage: "exclamationmark.triangle"
                    )
                    .foregroundStyle(FlintBrand.danger)
                    .fixedSize(horizontal: false, vertical: true)
                }
            }
            if savedConfig != nil || readState == .unavailable {
            Section {
                Toggle("Focus sessions", isOn: $restrictions.enabled)
                    .tint(FlintBrand.emberText)
                Toggle("Schedules and Sleep", isOn: $restrictions.applyDuringSchedules)
                    .tint(FlintBrand.emberText)
            } footer: {
                Text("""
                    Apply the Safari web-content filter during focus sessions, or during schedules \
                    and Sleep when that switch is on. While the filter is active, iOS also disables \
                    Private Browsing and locks Clear History and Website Data as a side effect.
                    """)
            }
                if readState == .unavailable || needsChildRecovery {
                    Section {
                        Button("Re-establish website rules") { attemptSave() }
                    } footer: {
                        Text("Easy commitments allow this repair. Harder requires a wait and confirmation; Hardcore keeps its current protection until it ends.")
                    }
                }

            if restrictions.enabled || restrictions.applyDuringSchedules {
                Section {
                    Picker("Mode", selection: $restrictions.filter) {
                        ForEach(FlintWebFilter.allCases, id: \.self) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }
                } footer: {
                    Text(restrictions.filter.detail)
                }

                if restrictions.filter == .allowedOnly {
                    DomainListSection(
                        title: "Allowed sites",
                        footer: "Safari can reach only these sites. Everything else is blocked.",
                        addPrompt: "Add an allowed site",
                        domains: $restrictions.allowedDomains
                    )
                } else {
                    DomainListSection(
                        title: "Also block",
                        footer: "Block these sites on top of the adult-content filter.",
                        addPrompt: "Add a site to block",
                        domains: $restrictions.blockedDomains
                    )
                    DomainListSection(
                        title: "Always allow",
                        footer: "Keep these sites reachable even when the filter would block them.",
                        addPrompt: "Add an allowed site",
                        domains: $restrictions.allowedDomains
                    )
                }

                Section {
                    Toggle("Block explicit music & podcasts", isOn: $restrictions.denyExplicitMedia)
                        .tint(FlintBrand.emberText)
                } footer: {
                    Text("Also applies Apple's explicit-content restriction to Music and Podcasts.")
                }
            }

            Section {
                VStack(alignment: .leading, spacing: 6) {
                    Text(Self.safariOnlyDisclosure)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(Self.safariCouplingDisclosure)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
                if let message = restrictions.validationMessage {
                    Section {
                        Label(message, systemImage: "exclamationmark.triangle")
                            .foregroundStyle(FlintBrand.danger)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                if let outcome {
                    let style = Self.statusStyle(for: outcome)
                    Section {
                        Label(Self.message(for: outcome), systemImage: style.symbol)
                            .foregroundStyle(style.color)
                            .fixedSize(horizontal: false, vertical: true)
                        if case let .deletionBlocked(blockers, nextOpportunity, hasOpenEnded) = outcome {
                            Button(Self.deletionBlockedActionTitle) {
                                blockedDeletion = RuleDeletionGuardPresentation(
                                    itemName: "blocked websites",
                                    itemType: "web",
                                    stableID: "blockedDomains",
                                    status: .blocked(from: blockers, nextOpportunity: nextOpportunity, hasOpenEnded: hasOpenEnded)
                                )
                            }
                            .accessibilityIdentifier("delete.web.blockedDomains")
                        } else if outcome == .confirmationRequired {
                            Button("Confirm website changes") { attemptSave(confirmed: true) }
                        } else if case .waiting = outcome {
                            Button("Check wait") { attemptSave() }
                        } else if case .protected = outcome {
                            Button("Try saving again") { attemptSave() }
                        } else if outcome == .busy || outcome == .unavailable {
                            Button("Try again") {
                                Task { await refresh(resetDraft: false); attemptSave() }
                            }
                        } else if case .invalid = outcome, restrictions.validationMessage == nil {
                            Button("Try saving again") { attemptSave() }
                        }
                    }
                }
            }
        }
        .flintForm()
        .navigationTitle("Web & Safari")
        .navigationBarTitleDisplayMode(.inline)
        .disabled(isSaving)
        .sheet(item: Binding(
            get: { blockedDeletion.map { WebBlockedSheetItem(presentation: $0) } },
            set: { if $0 == nil { blockedDeletion = nil } }
        )) { item in
            RuleDeletionGuardSheet(
                presentation: item.presentation,
                onCheckAgain: { recheckDeletionGuard() },
                onOpenEmergencyPass: { blockedDeletion = nil },
                onDismiss: { blockedDeletion = nil }
            )
        }
        .task { await refresh() }
        .onChange(of: restrictions) { newValue in
            guard !isReading, newValue != savedConfig else { outcome = nil; return }
            requestID = UUID().uuidString
            outcome = nil
            if savedConfig != nil { attemptSave() }
        }
        .onChange(of: outcome) { next in
            guard let announcement = Self.announcement(for: next) else { return }
            UIAccessibility.post(notification: .announcement, argument: announcement)
        }
    }

    private func attemptSave(confirmed: Bool = false) {
        guard readState != .busy, !isSaving else { return }
        let candidate = restrictions
        let identity = requestID
        isSaving = true
        Task { @MainActor in
            // Both transition locks can contend with monitor work. Never wait on the UI thread.
            let result = await Task.detached(priority: .userInitiated) {
                FlintWebRestrictionEditor().save(candidate, requestID: identity, confirmed: confirmed)
            }.value
            isSaving = false
            outcome = result
            if case let .deletionBlocked(blockers, nextOpportunity, hasOpenEnded) = result {
                blockedDeletion = RuleDeletionGuardPresentation(
                    itemName: "blocked websites",
                    itemType: "web",
                    stableID: "blockedDomains",
                    status: .blocked(from: blockers, nextOpportunity: nextOpportunity, hasOpenEnded: hasOpenEnded)
                )
            } else if result == .saved {
                savedConfig = candidate
                readState = .available(candidate)
                needsChildRecovery = false
                await FlintProtectionReconciler.shared.reconcile(trigger: .configEdit)
            } else if result == .unavailable || result == .busy {
                await refresh(resetDraft: false)
                if readState == .busy { outcome = .busy }
            }
        }
    }

    private func recheckDeletionGuard() {
        Task {
            let evaluated = await Task.detached(priority: .userInitiated) {
                FlintRuleDeletionGuard.evaluate()
            }.value
            switch evaluated {
            case .allowed:
                blockedDeletion = nil
            case .unavailable:
                blockedDeletion = RuleDeletionGuardPresentation(
                    itemName: "blocked websites",
                    itemType: "web",
                    stableID: "blockedDomains",
                    status: .unavailable
                )
            case let .blocked(blockers, nextOpportunity, hasOpenEnded):
                blockedDeletion = RuleDeletionGuardPresentation(
                    itemName: "blocked websites",
                    itemType: "web",
                    stableID: "blockedDomains",
                    status: .blocked(from: blockers, nextOpportunity: nextOpportunity, hasOpenEnded: hasOpenEnded)
                )
            }
        }
    }

    @MainActor
    private func refresh(resetDraft: Bool = true) async {
        guard !isReading else { return }
        isReading = true
        let state = await Task.detached(priority: .userInitiated) {
            FlintWebRestrictions.readForSettingsUI()
        }.value
        readState = state.preferences
        if let recovery = state.needsChildRecovery { needsChildRecovery = recovery }
        switch state.preferences {
        case let .available(config):
            savedConfig = config
            if resetDraft { restrictions = config; outcome = nil }
        case .unavailable: savedConfig = nil
        case .busy: break // A busy read never turns a known policy into unavailable intent.
        }
        isReading = false
    }

    static func statusStyle(for outcome: FlintWebRestrictionEditor.Outcome) -> (symbol: String, color: Color) {
        switch outcome {
        case .saved:
            return ("checkmark.circle", FlintBrand.bone)
        case .waiting, .confirmationRequired:
            return ("clock", FlintBrand.emberText)
        case .deletionBlocked, .protected, .busy, .unavailable, .invalid:
            return ("exclamationmark.triangle", FlintBrand.danger)
        }
    }

    static func announcement(for outcome: FlintWebRestrictionEditor.Outcome?) -> String? {
        guard let outcome else { return nil }
        if case .deletionBlocked = outcome { return nil }
        return message(for: outcome)
    }

    static func message(for outcome: FlintWebRestrictionEditor.Outcome) -> String {
        switch outcome {
        case .deletionBlocked:
            return "Blocked websites can’t be removed or allowed as exceptions while protection is active. Your draft was kept; nothing will change automatically."
        case .saved: return "Website rules saved."
        case let .protected(end):
            let deadline = end.map { "Protected until \($0.formatted(date: .abbreviated, time: .shortened)). " }
                ?? "Protected by an active block. "
            return deadline + "This weakening edit can't be saved during the block. Your changes remain a draft; no automatic change is scheduled."
        case let .waiting(seconds): return "Wait at least \(Int(ceil(seconds))) seconds, then check the wait and explicitly confirm these changes. Nothing has been saved."
        case .confirmationRequired: return "The wait is complete. Review your draft, then confirm to save these website changes."
        case .busy: return "Website rules or current commitments are busy. Try again shortly; your draft is preserved."
        case .unavailable: return "Couldn't verify the current protection state or save changes. Existing website rules were preserved."
        case let .invalid(message): return message
        }
    }
}

/// Inline validation reason when a non-empty domain entry cannot be added.
enum WebDomainAddIssue: Equatable {
    case invalidDomain
    case duplicate(String)
    case limitReached(Int)

    var message: String {
        switch self {
        case .invalidDomain:
            return "Enter a valid website address, like example.com."
        case let .duplicate(domain):
            return "\(domain) is already listed."
        case let .limitReached(cap):
            return "List limit reached (\(cap) sites). Remove a site before adding another."
        }
    }
}

/// Pure helpers shared by `DomainListSection` and regression tests so non-swipe removal
/// and swipe `.onDelete` mutate the exact same bound draft (preserving protection guards).
enum WebDomainListLogic {
    static func addIssue(
        input: String,
        existingDomains: [String],
        cap: Int = FlintShieldLimits.tokenCap
    ) -> WebDomainAddIssue? {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        guard let candidate = FlintWebRestrictions.normalizedDomain(trimmed) else {
            return .invalidDomain
        }
        let normalized = FlintWebRestrictions.normalizedDomains(existingDomains)
        if normalized.contains(candidate) {
            return .duplicate(candidate)
        }
        if normalized.count >= cap {
            return .limitReached(cap)
        }
        return nil
    }

    static func canAdd(
        input: String,
        existingDomains: [String],
        cap: Int = FlintShieldLimits.tokenCap
    ) -> Bool {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        return addIssue(input: trimmed, existingDomains: existingDomains, cap: cap) == nil
    }

    @discardableResult
    static func remove(domain: String, from domains: inout [String]) -> Bool {
        guard let index = domains.firstIndex(of: domain) else { return false }
        domains.remove(at: index)
        return true
    }

    static let removeAccessibilityHint = "Removes this website from the list."

    static func remove(atOffsets offsets: IndexSet, from domains: inout [String]) {
        domains.remove(atOffsets: offsets)
    }
}

/// An editable, validated list of domains: existing rows (visible Remove button + swipe to delete)
/// plus an add field that normalizes free-form input ("https://www.X.com/y" → "x.com"), explains
/// why non-empty invalid/duplicate/at-cap input cannot be added, and reflows cleanly at AX5.
struct DomainListSection: View {
    let title: String
    let footer: String
    let addPrompt: String
    @Binding var domains: [String]

    @State private var input: String
    @Environment(\.dynamicTypeSize) private var typeSize

    init(
        title: String,
        footer: String,
        addPrompt: String,
        domains: Binding<[String]>,
        initialInput: String = ""
    ) {
        self.title = title
        self.footer = footer
        self.addPrompt = addPrompt
        self._domains = domains
        self._input = State(initialValue: initialInput)
    }

    private var normalizedInput: String? { FlintWebRestrictions.normalizedDomain(input) }
    private var addIssue: WebDomainAddIssue? {
        WebDomainListLogic.addIssue(input: input, existingDomains: domains)
    }
    private var canAdd: Bool {
        WebDomainListLogic.canAdd(input: input, existingDomains: domains)
    }

    var body: some View {
        Section {
            ForEach(domains, id: \.self) { domain in
                domainRow(domain)
            }
            .onDelete { offsets in
                WebDomainListLogic.remove(atOffsets: offsets, from: &domains)
            }

            VStack(alignment: .leading, spacing: 6) {
                addRowLayout {
                    addField
                    addButton
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                if let addIssue {
                    Text(addIssue.message)
                        .font(FlintFont.text(13, weight: .medium, relativeTo: .footnote))
                        .foregroundStyle(FlintBrand.danger)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("webRestrictions.addIssue")
                }
            }
        } header: {
            Text(title)
        } footer: {
            Text(footer)
            if FlintWebRestrictions.normalizedDomains(domains).count >= FlintShieldLimits.tokenCap {
                Text("Limit: \(FlintShieldLimits.tokenCap) sites per list. Remove a site before adding another.")
            }
        }
    }

    private var addRowLayout: AnyLayout {
        typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10))
            : AnyLayout(HStackLayout(spacing: 10))
    }

    private func domainRow(_ domain: String) -> some View {
        let domainText = Text(domain)
            .foregroundStyle(FlintBrand.bone)
            .fixedSize(horizontal: false, vertical: true)

        return ViewThatFits(in: .horizontal) {
            if !typeSize.isAccessibilitySize {
                HStack(spacing: 12) {
                    domainText
                    Spacer(minLength: 8)
                    removeButton(for: domain, stacked: false).fixedSize()
                }
            }
            VStack(alignment: .leading, spacing: 4) {
                domainText
                removeButton(for: domain, stacked: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func removeButton(for domain: String, stacked: Bool) -> some View {
        Button(role: .destructive) {
            WebDomainListLogic.remove(domain: domain, from: &domains)
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "minus.circle.fill")
                    .font(.system(size: 16, weight: .medium))
                    .accessibilityHidden(true)
                Text("Remove")
                    .font(FlintFont.text(14, weight: .semibold, relativeTo: .subheadline))
            }
            .foregroundStyle(FlintBrand.danger)
            .padding(.leading, stacked ? 0 : 6)
            .padding(.trailing, 6)
            .frame(minWidth: 44, minHeight: 44, alignment: stacked ? .leading : .trailing)
            .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .accessibilityLabel("Remove \(domain)")
        .accessibilityHint(WebDomainListLogic.removeAccessibilityHint)
        .accessibilityInputLabels([Text("Remove \(domain)"), Text("Remove")])
    }

    private var addField: some View {
        TextField(addPrompt, text: $input)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .keyboardType(.URL)
            .submitLabel(.done)
            .onSubmit(add)
            .frame(minHeight: 44)
    }

    private var addButton: some View {
        Button(action: add) {
            Group {
                if typeSize.isAccessibilitySize {
                    Label("Add site", systemImage: "plus.circle.fill")
                        .font(FlintFont.text(16, weight: .semibold, relativeTo: .headline))
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                } else {
                    Image(systemName: "plus.circle.fill")
                        .font(.system(size: 22, weight: .medium))
                        .frame(minWidth: 44, minHeight: 44)
                        .fixedSize()
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .disabled(!canAdd)
        .foregroundStyle(canAdd ? FlintBrand.emberText : FlintBrand.mist.opacity(0.45))
        .accessibilityLabel("Add site")
        .accessibilityHint(addIssue?.message ?? "Adds this website to \(title.lowercased()).")
    }

    private func add() {
        guard let domain = normalizedInput, canAdd else {
            if let issue = addIssue {
                UIAccessibility.post(notification: .announcement, argument: issue.message)
            }
            return
        }
        domains.append(domain)
        input = ""
    }
}

private struct WebBlockedSheetItem: Identifiable {
    let id = UUID()
    let presentation: RuleDeletionGuardPresentation
}
