import SwiftUI
import FamilyControls
import FlintCore

/// In-app companion for Flint's Focus Filter. The per-Focus choices (which preset, how strict) are
/// set by iOS itself in Settings → Focus; this screen sets the defaults new filters pre-fill from
/// (via `FlintFocusFilter.suggestedFocusFilters`) and explains how to attach the filter.
struct FocusFilterView: View {
    @Environment(\.scenePhase) private var scenePhase
    @State private var config = FlintFocusFilterConfig.load()
    @State private var savedGroups: [FlintAppGroup]? = FlintSavedGroupReader.loadIfAvailable()
    /// The last Focus request Flint refused or couldn't finish (ADR-012 §1: never silent).
    @State private var refusal = FlintSessionHealth.load().lastRefusal

    private var availableGroups: [FlintAppGroup] { savedGroups ?? [] }

    static let durationRange: ClosedRange<Int> = 15...1425
    static let setupStepsAccessibilityLabel =
        "Open Settings, then Focus, pick a Focus, then Add Filter, then Flint."
    static let setupFooterAccessibilityLabel =
        "These defaults apply to new filters. Edit existing filters in Settings, then Focus."

    static func showsUnavailableSavedGroupTag(appGroupID: String?, savedGroups: [FlintAppGroup]?) -> Bool {
        guard let id = appGroupID else { return false }
        guard let groups = savedGroups else { return true }
        return !groups.contains(where: { $0.id == id })
    }

    static func isGroupPickerDisabled(savedGroups: [FlintAppGroup]?) -> Bool {
        savedGroups == nil
    }

    static func groupPickerAccessibilityHint(savedGroups: [FlintAppGroup]?) -> String {
        savedGroups == nil ? "Unavailable until saved app groups can be read." : ""
    }

    static func groupFooter(appGroupID: String?, savedGroups: [FlintAppGroup]?) -> String {
        guard let savedGroups else {
            return "Your saved default wasn’t changed. Reopen Flint to try loading saved app groups again."
        }
        if showsUnavailableSavedGroupTag(appGroupID: appGroupID, savedGroups: savedGroups) {
            return "The previously chosen app group is no longer saved. Pick another group or Last selection so new filters can pre-fill."
        }
        if savedGroups.isEmpty {
            return "Save an app group in Start focus to choose it here. Until then, Focus filters "
                + "block your last selection."
        }
        return "New Focus filters start from this preset; you can override it per-Focus in "
            + "Settings → Focus."
    }

    static func groupFooterAccessibilityLabel(appGroupID: String?, savedGroups: [FlintAppGroup]?) -> String {
        groupFooter(appGroupID: appGroupID, savedGroups: savedGroups)
            .replacingOccurrences(of: "Settings → Focus", with: "Settings, then Focus")
    }

    static func strictnessFooter(for breakLevel: BreakLevel) -> String {
        breakLevel == .easy
            ? "Easy blocks follow the Focus: they end when you turn the Focus off."
            : "Harder and Hardcore blocks run for a set time. Turning the Focus off asks to "
              + "end early under the same rules as the app: Harder waits first, Hardcore keeps "
              + "running until its end unless you use an available Emergency Pass."
    }

    var body: some View {
        Form {
            if let refusal {
                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(refusal.reason)
                            .font(FlintFont.text(13, relativeTo: .footnote))
                            .foregroundStyle(FlintBrand.bone)
                            .fixedSize(horizontal: false, vertical: true)
                        Text(refusal.at.formatted(date: .abbreviated, time: .shortened))
                            .font(FlintFont.text(12, relativeTo: .caption))
                            .foregroundStyle(FlintBrand.mist)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .accessibilityElement(children: .combine)

                    Button("Dismiss") {
                        FlintSessionHealth.clearRefusal()
                        self.refusal = nil
                        UIAccessibility.post(notification: .announcement, argument: "Focus message dismissed")
                    }
                    .frame(minHeight: 44, alignment: .leading)
                    .accessibilityLabel("Dismiss Focus message")
                    .accessibilityIdentifier("focusFilter.dismissRefusal")
                } header: {
                    Text(refusal.action == .start ? "Focus didn’t start a block" : "Focus off didn’t end the block")
                }
            }

            Section {
                Text("Attach Flint to a system Focus (Work, Sleep, …) so a block starts the moment "
                     + "that Focus turns on. If another session is already running, the Focus "
                     + "starts nothing.")
                    .font(FlintFont.text(13, relativeTo: .footnote))
                    .foregroundStyle(FlintBrand.mist)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Section {
                if savedGroups == nil {
                    Text("Saved app groups are unavailable right now. Reopen Flint or check your storage before changing defaults.")
                        .font(FlintFont.text(13, relativeTo: .footnote))
                        .foregroundStyle(FlintBrand.danger)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Picker(selection: $config.appGroupID) {
                    Text("Last selection").tag(String?.none)
                    if Self.showsUnavailableSavedGroupTag(appGroupID: config.appGroupID, savedGroups: savedGroups),
                       let missingID = config.appGroupID {
                        Text("Unavailable saved group").tag(String?.some(missingID))
                    }
                    ForEach(availableGroups) { group in
                        Text(FlintDisplayText.trimmedName(group.name, fallback: "App group"))
                            .tag(String?.some(group.id))
                    }
                } label: {
                    Text("App group")
                        .fixedSize(horizontal: false, vertical: true)
                }
                .pickerStyle(.navigationLink)
                .frame(minHeight: 44)
                .disabled(Self.isGroupPickerDisabled(savedGroups: savedGroups))
                .accessibilityLabel("App group")
                .accessibilityHint(Self.groupPickerAccessibilityHint(savedGroups: savedGroups))
                .accessibilityIdentifier("focusFilter.group")
            } header: {
                Text("Default preset")
            } footer: {
                Text(Self.groupFooter(appGroupID: config.appGroupID, savedGroups: savedGroups))
                    .foregroundStyle(FlintBrand.mist)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel(Self.groupFooterAccessibilityLabel(
                        appGroupID: config.appGroupID,
                        savedGroups: savedGroups
                    ))
            }

            Section {
                Picker(selection: $config.breakLevel) {
                    ForEach(BreakLevel.allCases, id: \.self) { level in
                        Text(strictnessLabel(level)).tag(level)
                    }
                } label: {
                    Text("Strictness")
                        .fixedSize(horizontal: false, vertical: true)
                }
                .pickerStyle(.navigationLink)
                .frame(minHeight: 44)
                .accessibilityLabel("Strictness")
                .accessibilityIdentifier("focusFilter.strictness")

                if config.breakLevel != .easy {
                    RuleCountControl(
                        title: "Block duration",
                        value: $config.durationMinutes,
                        range: Self.durationRange,
                        unit: .minutes,
                        step: 15
                    )
                    .padding(.vertical, 4)
                    .accessibilityIdentifier("focusFilter.duration")
                }
            } footer: {
                Text(Self.strictnessFooter(for: config.breakLevel))
                    .foregroundStyle(FlintBrand.mist)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Section {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "moon.circle")
                        .foregroundStyle(FlintBrand.emberText)
                        .accessibilityHidden(true)
                    Text("Settings → Focus → pick a Focus → Add Filter → Flint")
                        .font(FlintFont.text(13, relativeTo: .footnote))
                        .foregroundStyle(FlintBrand.bone)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityLabel(Self.setupStepsAccessibilityLabel)
                }
                .padding(.vertical, 2)
            } header: {
                Text("How to turn it on")
            } footer: {
                Text("These defaults apply to new filters. Edit existing filters in Settings → Focus.")
                    .foregroundStyle(FlintBrand.mist)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel(Self.setupFooterAccessibilityLabel)
            }
        }
        // .flintForm() already applies .flintTabBarInset() for floating tab bar clearance.
        .flintForm()
        .navigationTitle("Focus Filter")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { reload() }
        .onChange(of: scenePhase) { phase in
            if phase == .active { reload() }
        }
        // Persist every edit so newly-created Focus filters pick up the latest defaults.
        .onChange(of: config) { newValue in
            var saved = newValue
            if saved.breakLevel != .easy, saved.durationMinutes < 15 { saved.durationMinutes = 60 }
            if saved != newValue { config = saved }
            saved.save()
        }
    }

    private func reload() {
        savedGroups = FlintSavedGroupReader.loadIfAvailable()
        refusal = FlintSessionHealth.load().lastRefusal
    }

    private func strictnessLabel(_ level: BreakLevel) -> String {
        switch level {
        case .easy: return "Easy to stop"
        case .harder: return "Harder to stop"
        case .hardcore: return "Hardcore"
        }
    }
}
