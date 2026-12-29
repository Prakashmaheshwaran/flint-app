import SwiftUI
import UIKit
import FamilyControls
import FlintCore

enum StartFocusDurationEntry {
    static let range: ClosedRange<Int> = 5...240
    static let step: Int = 1
    static let stepperIncrement: Int = 5

    static func draft(current: Int) -> RuleNumberDraft {
        RuleNumberDraft(original: current, range: range, step: step)
    }
}

/// Pure confirmation dialog copy for `StartFocusSheet`, covering Hardcore starts, running-session
/// replacements, and matured Harder replacement waits (`B-P2-3`).
enum StartFocusConfirmationCopy {
    static func title(for reason: FlintSessionConfirmationReason?, breakLevel: BreakLevel) -> String {
        switch reason {
        case .hardcoreReplacing, .hardcoreReplacingAfterHarderWait:
            return "Replace with a Hardcore block?"
        case .replaceRunning, .replaceAfterHarderWait:
            return "Replace the running session?"
        case .hardcoreStart:
            return "Start a Hardcore block?"
        case nil:
            return breakLevel == .hardcore ? "Start a Hardcore block?" : "Replace the running session?"
        }
    }

    static func confirmButtonTitle(for reason: FlintSessionConfirmationReason?, breakLevel: BreakLevel) -> String {
        switch reason {
        case .hardcoreReplacing, .hardcoreReplacingAfterHarderWait:
            return "Replace with Hardcore"
        case .replaceRunning, .replaceAfterHarderWait:
            return "Replace"
        case .hardcoreStart:
            return "Start Hardcore"
        case nil:
            return breakLevel == .hardcore ? "Start Hardcore" : "Replace"
        }
    }

    static func message(
        for reason: FlintSessionConfirmationReason?,
        breakLevel: BreakLevel,
        committedMinutes: Int,
        pomodoroPlan: FlintPomodoroPlan?
    ) -> String {
        switch reason {
        case .replaceAfterHarderWait:
            if committedMinutes <= 0 {
                return "Your Harder wait is finished. Replace the running session with this open-ended block?"
            }
            return "Your Harder wait is finished. Replace the running session with this \(committedMinutes)-minute block?"
        case .hardcoreReplacingAfterHarderWait:
            if let plan = pomodoroPlan {
                return "Your Harder wait is finished. Replace the running session with \(plan.rounds) rounds of \(plan.focusMinutes) minutes and planned \(plan.restMinutes)-minute rests (\(plan.totalMinutes) minutes total)? You can’t end a Hardcore block early or skip a rest. It ends on its own, or with your Emergency Pass."
            }
            return "Your Harder wait is finished. Replace the running session with a \(committedMinutes)-minute Hardcore block? You can’t end a Hardcore block early. It ends on its own, or with your Emergency Pass."
        default:
            if breakLevel == .hardcore {
                if let plan = pomodoroPlan {
                    return "This is one commitment: \(plan.rounds) rounds of \(plan.focusMinutes) minutes with planned \(plan.restMinutes)-minute rests — \(plan.totalMinutes) minutes. You can't end it early or skip a rest. It ends on its own, or with your Emergency Pass."
                }
                return "You can't end it early. It ends after \(committedMinutes) minutes, or with your Emergency Pass."
            }
            if let plan = pomodoroPlan {
                return "The session that's running now ends and this \(plan.totalMinutes)-minute Pomodoro chain takes its place. Its planned rests are part of the commitment."
            }
            return "The session that's running now ends and this one takes its place."
        }
    }
}

/// The Start focus sheet: selection -> duration presets/custom (or Pomodoro) -> strictness and
/// release terms -> pinned Start focus action.
struct StartFocusSheet: View {
    @ObservedObject var vm: SessionViewModel
    let onClose: () -> Void

    @State private var showPicker = false
    @State private var showSaveGroup = false
    @State private var groupName = ""
    @State private var editingDuration: RuleNumberDraft?
    @AppStorage(FlintTypingChallengePreference.key) private var harderTypingChallengeEnabled = false
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.scenePhase) private var scenePhase

    private let durations = [25, 45, 60, 90]

    var body: some View {
        GeometryReader { geometry in
            let gutter: CGFloat = geometry.size.width <= 380 ? 16 : 20
            ZStack {
                FlintBrand.ground.ignoresSafeArea()
                VStack(alignment: .leading, spacing: 0) {
                    FlintSheetGrabber()

                    headerRow
                        .padding(.horizontal, gutter)
                        .padding(.top, 10)

                    ScrollView(showsIndicators: false) {
                        VStack(alignment: .leading, spacing: 20) {
                            modeToggle
                                .padding(.horizontal, gutter)
                                .padding(.top, 14)

                            if vm.isPomodoro {
                                pomodoroSection
                                    .padding(.horizontal, gutter)
                            } else {
                                VStack(alignment: .leading, spacing: 14) {
                                    durationPicker
                                        .padding(.horizontal, gutter)
                                    presets(gutter: gutter)
                                }
                            }

                            VStack(alignment: .leading, spacing: 10) {
                                modeControl
                                    .padding(.horizontal, gutter)
                                blockRow
                                    .padding(.horizontal, gutter)
                                PickerFreezeTip()
                                    .padding(.horizontal, gutter + 4)
                                if vm.groupsUnavailable {
                                    RuleReadFailureCard(list: .groups, retry: vm.refreshGroups)
                                        .padding(.horizontal, gutter)
                                } else if vm.allowListMode {
                                    allowListGroupControls
                                        .padding(.horizontal, gutter)
                                } else if !vm.savedGroups.isEmpty || vm.selectionCount > 0 {
                                    groupChips(gutter: gutter)
                                }
                                if let groupFeedback = vm.groupFeedback {
                                    Text(groupFeedback)
                                        .font(FlintFont.text(13, weight: .medium))
                                        .foregroundStyle(FlintBrand.danger)
                                        .fixedSize(horizontal: false, vertical: true)
                                        .padding(.horizontal, gutter + 4)
                                }
                                if vm.allowListMode {
                                    if vm.allowListHasIgnoredSelections {
                                        Text("Flint skips category and website picks when keeping apps open or saving this group.")
                                            .font(FlintFont.text(12, weight: .medium, relativeTo: .footnote))
                                            .foregroundStyle(FlintBrand.emberText)
                                            .fixedSize(horizontal: false, vertical: true)
                                            .lineSpacing(3)
                                            .padding(.horizontal, gutter + 4)
                                    }
                                    if FlintAllowListGuidance.showsEssentialsGuardrail(
                                        allowListMode: vm.allowListMode,
                                        allowedAppCount: vm.allowListAppsSelection.applicationTokens.count
                                    ) {
                                        AllowListEssentialsGuardrail()
                                            .padding(.horizontal, gutter)
                                    }
                                    Text(Self.allowListSafariNote)
                                        .flintSecondary(12)
                                        .fixedSize(horizontal: false, vertical: true)
                                        .lineSpacing(3)
                                        .padding(.horizontal, gutter + 4)
                                }
                            }

                            VStack(alignment: .leading, spacing: 10) {
                                Text("Break level")
                                    .flintSection()
                                    .padding(.horizontal, 4)
                                    .accessibilityAddTraits(.isHeader)
                                breakLevels
                                Text(note(for: vm.breakLevel))
                                    .flintSecondary(13)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .lineSpacing(3)
                                    .padding(.horizontal, 4)
                                if vm.breakLevel == .harder {
                                    harderTypingChallengeRow
                                }
                            }
                            .padding(.horizontal, gutter)

                            if typeSize.isAccessibilitySize {
                                footer
                                    .padding(.horizontal, gutter)
                                    .padding(.top, 6)
                            }
                        }
                        .padding(.bottom, 20)
                    }
                    .accessibilityIdentifier("startFocus.scroll")

                    if !typeSize.isAccessibilitySize {
                        footer
                            .padding(.horizontal, gutter)
                            .padding(.top, 12)
                            .padding(.bottom, 16)
                            .background(FlintBrand.ground)
                    }
                }
            }
        }
        .presentationDragIndicator(.hidden)
        .familyActivityPicker(isPresented: $showPicker, selection: pickerSelection)
        .onChange(of: vm.selection) { _ in vm.persistSelection() }
        .onChange(of: vm.allowListMode) { _ in
            showSaveGroup = false
            groupName = ""
            vm.errorText = nil
            vm.groupFeedback = nil
            vm.refreshGroups()
        }
        .onChange(of: scenePhase) { phase in
            if phase == .active { vm.refreshGroups() }
        }
        .onChange(of: vm.errorText) { message in
            guard let message, !message.isEmpty else { return }
            UIAccessibility.post(notification: .announcement, argument: message)
        }
        .onChange(of: vm.groupFeedback) { message in
            guard let message, !message.isEmpty else { return }
            UIAccessibility.post(notification: .announcement, argument: message)
        }
        .confirmationDialog(
            StartFocusConfirmationCopy.title(for: vm.pendingStartConfirmation, breakLevel: vm.breakLevel),
            isPresented: Binding(
                get: { vm.confirmingHardcore },
                set: { presented in
                    if !presented { vm.cancelPendingStartConfirmation() }
                }
            ),
            titleVisibility: .visible,
            presenting: vm.pendingStartConfirmation
        ) { reason in
            Button(StartFocusConfirmationCopy.confirmButtonTitle(for: reason, breakLevel: vm.breakLevel)) {
                vm.confirmPendingStart(reason: reason)
                if vm.active != nil { onClose() }
            }
            Button("Cancel", role: .cancel) {
                vm.cancelPendingStartConfirmation()
            }
        } message: { reason in
            Text(
                StartFocusConfirmationCopy.message(
                    for: reason,
                    breakLevel: vm.breakLevel,
                    committedMinutes: vm.committedMinutes,
                    pomodoroPlan: vm.pomodoroPlan
                )
            )
        }
        .alert(vm.allowListMode ? "Save kept apps as group" : "Save as group", isPresented: $showSaveGroup) {
            TextField("Name", text: $groupName)
            Button("Save") {
                if vm.saveSelectionAsGroup(name: groupName) { groupName = "" }
            }
            Button("Cancel", role: .cancel) { groupName = "" }
        } message: {
            Text(vm.saveGroupPromptMessage)
        }
        .sheet(item: Binding(
            get: { vm.blockedGroupDeletion.map { GroupBlockedSheetItem(presentation: $0) } },
            set: { if $0 == nil { vm.blockedGroupDeletion = nil } }
        )) { item in
            RuleDeletionGuardSheet(
                presentation: item.presentation,
                onCheckAgain: { vm.recheckBlockedGroupDeletion() },
                onOpenEmergencyPass: {
                    vm.blockedGroupDeletion = nil
                    onClose()
                },
                onDismiss: { vm.blockedGroupDeletion = nil }
            )
        }
        .sheet(item: $editingDuration) { snapshot in
            RuleNumberEntry(
                draft: snapshot,
                title: "Focus duration",
                unit: .minutes,
                editable: true,
                value: $vm.durationMinutes
            )
        }
        .onAppear { vm.refreshGroups() }
    }

    private var headerRow: some View {
        let titleView = Text("Start focus")
            .flintTitle(30)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(.isHeader)
        let closeButton = Button(action: onClose) {
            Image(systemName: "xmark").font(.system(size: 15, weight: .semibold))
        }
        .buttonStyle(CircleIconButtonStyle(size: 44, filled: true))
        .accessibilityLabel("Close")

        return ViewThatFits(in: .horizontal) {
            HStack(alignment: .center, spacing: 12) {
                titleView
                Spacer(minLength: 12)
                closeButton
            }
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Spacer()
                    closeButton
                }
                titleView
            }
        }
    }

    static func primaryButtonAccessibilityLabel(isPomodoro: Bool, committedMinutes: Int) -> String {
        isPomodoro
            ? "Begin Pomodoro, \(FocusHistoryText.spokenDuration(TimeInterval(committedMinutes * 60)))"
            : "Begin \(committedMinutes) minutes"
    }

    static func primaryButtonDisabledHint(
        startSelectionCount: Int,
        allowListMode: Bool,
        allowListIssueMessage: String?,
        isPomodoro: Bool,
        hasValidPomodoroPlan: Bool
    ) -> String {
        if startSelectionCount == 0 {
            return allowListMode
                ? (allowListIssueMessage ?? FlintSelectionIssue.emptyAllowList.message)
                : "Choose what rests first."
        }
        if isPomodoro && !hasValidPomodoroPlan {
            return "Choose valid Pomodoro focus, rest, and round values first."
        }
        return ""
    }

    static func spokenPomodoroValue(title: String, value: Int, unit: String) -> String {
        switch unit {
        case "min":
            return "\(title), \(value) \(value == 1 ? "minute" : "minutes")"
        case "rounds":
            return "\(title), \(value) \(value == 1 ? "round" : "rounds")"
        case "":
            return "\(title), \(value)"
        default:
            return "\(title), \(value) \(unit)"
        }
    }

    private var footer: some View {
        let primaryHint = Self.primaryButtonDisabledHint(
            startSelectionCount: vm.startSelectionCount,
            allowListMode: vm.allowListMode,
            allowListIssueMessage: vm.startSelectionIssue?.message(for: .allowList),
            isPomodoro: vm.isPomodoro,
            hasValidPomodoroPlan: vm.pomodoroPlan != nil
        )
        return VStack(spacing: 8) {
            Button {
                vm.start()
                if vm.active != nil { onClose() }
            } label: {
                Text(vm.isPomodoro ? "Begin Pomodoro · \(vm.committedMinutes) min" : "Begin \(vm.committedMinutes) minutes")
            }
            .buttonStyle(EmberButtonStyle())
            .disabled(vm.startSelectionCount == 0 || (vm.isPomodoro && vm.pomodoroPlan == nil))
            .accessibilityLabel(Self.primaryButtonAccessibilityLabel(
                isPomodoro: vm.isPomodoro,
                committedMinutes: vm.committedMinutes
            ))
            .accessibilityHint(primaryHint)
            if let error = vm.errorText {
                Text(error)
                    .font(FlintFont.text(13))
                    .foregroundStyle(FlintBrand.danger)
                    .frame(maxWidth: .infinity)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                if vm.needsProtectionResume {
                    Button("Resume protection now", action: vm.resumeProtectionNow).buttonStyle(QuietButtonStyle())
                }
            } else if vm.startSelectionCount == 0 {
                Text(vm.allowListMode
                     ? (vm.startSelectionIssue?.message(for: .allowList) ?? FlintSelectionIssue.emptyAllowList.message)
                     : "Choose what rests first.")
                    .flintSecondary()
                    .frame(maxWidth: .infinity)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    static let allowListSafariNote =
        "Only the apps you pick stay open. Screen Time blocks other apps and websites—including in-app web pages unless Safari is also on your Allow List. Your Block List stays unchanged."

    // MARK: Duration

    private var durationPicker: some View {
        VStack(spacing: 14) {
            ViewThatFits(in: .horizontal) {
                if !typeSize.isAccessibilitySize {
                    HStack {
                        lessTime
                        Spacer(minLength: 8)
                        durationValue
                        Spacer(minLength: 8)
                        moreTime
                    }
                }
                VStack(spacing: 12) {
                    durationValue
                    HStack(spacing: 24) {
                        lessTime
                        moreTime
                    }
                }
                .frame(maxWidth: .infinity)
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8),
                                     count: typeSize.isAccessibilitySize ? 2 : 4), spacing: 8) {
                ForEach(durations, id: \.self) { minutes in
                    Button("\(minutes)") { vm.durationMinutes = minutes }
                        .buttonStyle(ChipButtonStyle(selected: vm.durationMinutes == minutes, height: 44, stretch: true))
                        .accessibilityLabel("\(minutes) minutes")
                        .accessibilityAddTraits(vm.durationMinutes == minutes ? .isSelected : [])
                }
            }
        }
        .padding(16)
        .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(FlintBrand.card))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(FlintBrand.border))
    }

    private var durationValue: some View {
        Button {
            editingDuration = StartFocusDurationEntry.draft(current: vm.durationMinutes)
        } label: {
            VStack(spacing: 2) {
                Text("\(vm.durationMinutes)")
                    .font(FlintFont.display(72, relativeTo: .largeTitle))
                    .tracking(-1.8)
                    .monospacedDigit()
                    .foregroundStyle(FlintBrand.bone)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                HStack(spacing: 5) {
                    Text("MINUTES")
                        .font(FlintFont.text(11.5, weight: .semibold, relativeTo: .caption))
                        .tracking(2)
                        .foregroundStyle(FlintBrand.mist)
                        .fixedSize(horizontal: false, vertical: true)
                    Image(systemName: "pencil")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(FlintBrand.emberText)
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .frame(minWidth: 44, minHeight: 44)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(FlintBrand.bone(0.05)))
            .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Focus duration")
        .accessibilityValue("\(vm.durationMinutes) minutes")
        .accessibilityHint("Double tap to enter custom minutes")
        .accessibilityIdentifier("startFocus.durationValue")
    }

    private var lessTime: some View {
        Button {
            vm.durationMinutes = max(
                StartFocusDurationEntry.range.lowerBound,
                vm.durationMinutes - StartFocusDurationEntry.stepperIncrement
            )
        } label: {
            Image(systemName: "minus").font(.system(size: 17, weight: .medium))
        }
        .buttonStyle(CircleIconButtonStyle(size: 48))
        .accessibilityLabel("Five minutes less")
    }

    private var moreTime: some View {
        Button {
            vm.durationMinutes = min(
                StartFocusDurationEntry.range.upperBound,
                vm.durationMinutes + StartFocusDurationEntry.stepperIncrement
            )
        } label: {
            Image(systemName: "plus").font(.system(size: 17, weight: .medium))
        }
        .buttonStyle(CircleIconButtonStyle(size: 48))
        .accessibilityLabel("Five minutes more")
    }

    // MARK: Presets (full-bleed horizontal rail, no outer crop)

    @ViewBuilder
    private func presets(gutter: CGFloat) -> some View {
        if typeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(presetChoices, id: \.name) { preset in
                    presetChipButton(preset)
                }
            }
            .padding(.horizontal, gutter)
            .padding(.vertical, 4)
        } else {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 12) {
                    ForEach(presetChoices, id: \.name) { preset in
                        presetChipButton(preset)
                    }
                }
                .padding(.horizontal, gutter)
                .padding(.vertical, 6)
            }
            .accessibilityIdentifier("startFocus.presets")
        }
    }

    private func presetChipButton(_ preset: (name: String, minutes: Int)) -> some View {
        Button {
            vm.durationMinutes = preset.minutes
        } label: {
            HStack(spacing: 5) {
                Text(preset.name)
                Text(minutesLabel(preset.minutes))
                    .foregroundStyle(vm.durationMinutes == preset.minutes ? FlintBrand.onBone.opacity(0.75) : FlintBrand.mist)
            }
            .fixedSize(horizontal: !typeSize.isAccessibilitySize, vertical: true)
        }
        .buttonStyle(ChipButtonStyle(selected: vm.durationMinutes == preset.minutes))
        .accessibilityLabel("\(preset.name), \(preset.minutes) minutes")
    }

    private let presetChoices: [(name: String, minutes: Int)] = [
        ("Deep study", 90), ("Commute", 30), ("Workout", 60), ("Reading", 30)
    ]

    // MARK: Pomodoro

    private var modeToggle: some View {
        FlintSegmented(
            options: [(false, "Focus"), (true, "Pomodoro")],
            selection: $vm.isPomodoro,
            height: 44
        )
        .accessibilityLabel("Session type")
    }

    private var pomodoroSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            pomodoroRow("Focus", value: vm.pomodoroFocusMinutes, unit: "min", range: 5...120, step: 5) {
                vm.pomodoroFocusMinutes = $0
            }
            pomodoroRow("Rest", value: vm.pomodoroRestMinutes, unit: "min", range: 1...60, step: 1) {
                vm.pomodoroRestMinutes = $0
                if let long = vm.pomodoroLongRestMinutes, long < $0 { vm.pomodoroLongRestMinutes = $0 }
            }
            pomodoroRow("Rounds", value: vm.pomodoroRounds, unit: "", range: 2...8, step: 1) {
                vm.pomodoroRounds = $0
                if $0 < 3 {
                    vm.pomodoroLongRestMinutes = nil
                    vm.pomodoroLongRestEvery = nil
                } else if let every = vm.pomodoroLongRestEvery, every > $0 - 1 {
                    vm.pomodoroLongRestEvery = max(2, $0 - 1)
                }
            }
            if vm.pomodoroRounds > 2 { longRestControls }
            Text(pomodoroSummary)
                .flintSecondary(13)
                .fixedSize(horizontal: false, vertical: true)
            Text("Rests are planned and part of this commitment: they can't be skipped, shortened or extended. Your break level applies to the whole chain, and stopping ends the remaining rounds.")
                .flintSecondary(12)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("pomodoro.disclosure")
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(FlintBrand.card))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(FlintBrand.border))
    }

    private func pomodoroRow(_ title: String, value: Int, unit: String, range: ClosedRange<Int>,
                             step: Int, set: @escaping (Int) -> Void) -> some View {
        let titleView = Text(title)
            .font(FlintFont.text(15, weight: .semibold))
            .foregroundStyle(FlintBrand.bone)
            .fixedSize(horizontal: false, vertical: true)
        let atMin = value <= range.lowerBound
        let atMax = value >= range.upperBound
        let controls = HStack(spacing: 10) {
            Button { set(max(range.lowerBound, value - step)) } label: {
                Image(systemName: "minus").font(.system(size: 13, weight: .semibold))
            }
            .buttonStyle(CircleIconButtonStyle(size: 44))
            .disabled(atMin)
            .opacity(atMin ? 0.45 : 1)
            .accessibilityLabel("Less \(title.lowercased())")
            .accessibilityHint(atMin ? "At minimum." : "Decreases \(title.lowercased()) by \(step).")
            Text(unit.isEmpty ? "\(value)" : "\(value) \(unit)")
                .font(FlintFont.text(16, weight: .semibold))
                .monospacedDigit()
                .frame(minWidth: 64)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .foregroundStyle(FlintBrand.bone)
                .accessibilityLabel(Self.spokenPomodoroValue(title: title, value: value, unit: unit))
            Button { set(min(range.upperBound, value + step)) } label: {
                Image(systemName: "plus").font(.system(size: 13, weight: .semibold))
            }
            .buttonStyle(CircleIconButtonStyle(size: 44))
            .disabled(atMax)
            .opacity(atMax ? 0.45 : 1)
            .accessibilityLabel("More \(title.lowercased())")
            .accessibilityHint(atMax ? "At maximum." : "Increases \(title.lowercased()) by \(step).")
        }
        return ViewThatFits(in: .horizontal) {
            if !typeSize.isAccessibilitySize {
                HStack(spacing: 10) {
                    titleView
                    Spacer(minLength: 8)
                    controls
                }
            }
            VStack(alignment: .leading, spacing: 8) {
                titleView
                controls
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .contain)
    }

    private var longRestControls: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle(isOn: Binding(
                get: { vm.pomodoroLongRestMinutes != nil },
                set: { on in
                    vm.pomodoroLongRestMinutes = on ? max(15, vm.pomodoroRestMinutes) : nil
                    vm.pomodoroLongRestEvery = on ? 2 : nil
                })) {
                Text("Long rest").font(FlintFont.text(15, weight: .semibold)).foregroundStyle(FlintBrand.bone)
            }
            .toggleStyle(EmberToggleStyle())
            if vm.pomodoroLongRestMinutes != nil {
                pomodoroRow("Long rest", value: vm.pomodoroLongRestMinutes ?? 15, unit: "min",
                            range: max(5, vm.pomodoroRestMinutes)...60, step: 5) {
                    vm.pomodoroLongRestMinutes = $0
                }
                pomodoroRow("Every", value: vm.pomodoroLongRestEvery ?? 2, unit: "rounds",
                            range: 2...max(2, vm.pomodoroRounds - 1), step: 1) {
                    vm.pomodoroLongRestEvery = $0
                }
            }
        }
    }

    private var pomodoroSummary: String {
        guard let plan = vm.pomodoroPlan else {
            return "These settings aren't valid yet: focus 5–120, rest 1–60, rounds 2–8."
        }
        return "\(plan.rounds) rounds of \(plan.focusMinutes) min with \(plan.restMinutes)-min rests — \(plan.totalMinutes) min in all."
    }

    private func minutesLabel(_ minutes: Int) -> String {
        minutes % 60 == 0 ? "\(minutes / 60)h" : "\(minutes)m"
    }

    // MARK: Mode and apps

    private var modeControl: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Mode")
                .flintSection()
                .padding(.horizontal, 4)
                .accessibilityAddTraits(.isHeader)
            FlintSegmented(options: [(false, "Block list"), (true, "Allow list")], selection: $vm.allowListMode)
                .accessibilityLabel("Session mode")
        }
    }

    private var pickerSelection: Binding<FamilyActivitySelection> {
        vm.allowListMode ? $vm.allowListSelection : $vm.selection
    }

    private var allowListGroupSelection: Binding<FamilyActivitySelection> {
        Binding(
            get: { vm.allowListAppsSelection },
            set: { _ = vm.applyAllowListGroupSelection($0) }
        )
    }

    private var allowListGroupControls: some View {
        VStack(alignment: .leading, spacing: 8) {
            SavedRuleGroup(selection: allowListGroupSelection, context: .allowList)
            if vm.startSelectionCount > 0 {
                saveGroupButton(
                    title: "Save kept apps as group",
                    hint: "Saves only individually picked apps without changing your Block List."
                )
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func saveGroupButton(title: String, hint: String) -> some View {
        let cornerRadius: CGFloat = typeSize.isAccessibilitySize ? 18 : 22
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        return Button { showSaveGroup = true } label: {
            Text(title)
                .font(FlintFont.text(13, weight: .semibold))
                .foregroundStyle(FlintBrand.mist)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .frame(minHeight: 44)
                .overlay(shape.strokeBorder(FlintBrand.controlBorder,
                                            style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
                .contentShape(shape)
        }
        .buttonStyle(.plain)
        .accessibilityHint(hint)
    }

    private var blockRow: some View {
        Button { showPicker = true } label: {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        let titleLabel = Text(groupTitle)
                            .font(FlintFont.text(15, weight: .semibold, relativeTo: .headline))
                            .foregroundStyle(FlintBrand.bone)
                        if let summary = countSummary {
                            ViewThatFits(in: .horizontal) {
                                HStack(spacing: 5) {
                                    titleLabel.fixedSize()
                                    Text("· \(summary)")
                                        .font(FlintFont.text(15, weight: .medium, relativeTo: .subheadline))
                                        .foregroundStyle(FlintBrand.mist)
                                        .fixedSize()
                                }
                                VStack(alignment: .leading, spacing: 2) {
                                    titleLabel.fixedSize(horizontal: false, vertical: true)
                                    Text(summary)
                                        .font(FlintFont.text(15, weight: .medium, relativeTo: .subheadline))
                                        .foregroundStyle(FlintBrand.mist)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                        } else {
                            titleLabel.fixedSize(horizontal: false, vertical: true)
                        }
                        Text(vm.allowListMode ? "Tap to choose individual apps that stay open"
                                              : "Tap to change apps or pick a group")
                            .flintSecondary(12)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    FlintChevron()
                }
                if vm.startSelectionCount > 0 {
                    FlintAppIconStack(
                        targets: vm.startSelection.flintPickedTargets,
                        size: 36,
                        border: FlintBrand.card,
                        limit: 6,
                        resting: false,
                        totalCount: vm.startSelectionCount
                    )
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(FlintBrand.card))
            .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(FlintBrand.border))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityAppsLabel)
        .accessibilityHint("Opens Apple’s picker")
    }

    private var groupTitle: String {
        if vm.allowListMode { return "Apps to keep available" }
        return vm.savedGroups.first { $0.selection == vm.selection }.map { FlintDisplayText.trimmedName($0.name, fallback: "What rests") } ?? "What rests"
    }

    private var countSummary: String? {
        let counts = SelectionCounts(apps: vm.startSelection.applicationTokens.count,
                                     categories: vm.startSelection.categoryTokens.count,
                                     sites: vm.startSelection.webDomainTokens.count)
        return counts.total == 0 ? nil : counts.summary
    }

    private var accessibilityAppsLabel: String {
        let counts = SelectionCounts(apps: vm.startSelection.applicationTokens.count,
                                     categories: vm.startSelection.categoryTokens.count,
                                     sites: vm.startSelection.webDomainTokens.count)
        let kind = vm.allowListMode ? "Apps to keep available" : groupTitle
        return counts.total == 0 ? "\(kind), choose apps" : "\(kind), \(counts.spokenSummary)"
    }

    @ViewBuilder
    private func groupChips(gutter: CGFloat) -> some View {
        let content = Group {
            ForEach(vm.savedGroups) { group in
                let name = FlintDisplayText.trimmedName(group.name, fallback: "Group")
                Button { _ = vm.applyGroup(group) } label: {
                    HStack(spacing: 8) {
                        if !typeSize.isAccessibilitySize {
                            FlintAppIconStack(
                                targets: group.selection.flintPickedTargets,
                                size: 22,
                                border: FlintBrand.card,
                                limit: 2,
                                totalCount: group.itemCount
                            )
                        }
                        Text(name)
                            .font(FlintFont.text(13, weight: .semibold))
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: !typeSize.isAccessibilitySize, vertical: true)
                    }
                    .fixedSize(horizontal: !typeSize.isAccessibilitySize, vertical: true)
                }
                .buttonStyle(GroupChipButtonStyle(selected: group.selection == vm.selection))
                .accessibilityLabel("\(name), \(FlintDisplayText.itemCount(group.itemCount))")
                .accessibilityAddTraits(group.selection == vm.selection ? .isSelected : [])
                .accessibilityHint("Copies this group into your Block List draft.")
                .accessibilityAction(named: "Delete group") {
                    vm.deleteGroup(group)
                }
                .contextMenu {
                    Button(role: .destructive) { vm.deleteGroup(group) } label: {
                        Label("Delete group", systemImage: "trash")
                    }
                }
            }
            if vm.selectionCount > 0 {
                saveGroupButton(
                    title: "Save as group",
                    hint: "Saves this Block List selection as a reusable group."
                )
            }
        }
        if typeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 8) { content }
                .padding(.horizontal, gutter)
                .padding(.vertical, 4)
        } else {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 12) { content }
                    .padding(.horizontal, gutter)
                    .padding(.vertical, 6)
            }
            .accessibilityIdentifier("startFocus.groups")
        }
    }

    // MARK: Break level

    private var breakLevels: some View {
        VStack(spacing: 10) {
            ForEach(BreakLevel.allCases, id: \.self) { level in
                breakLevelRow(level)
            }
        }
    }

    private func breakLevelRow(_ level: BreakLevel) -> some View {
        let selected = vm.breakLevel == level
        return Button { vm.breakLevel = level } label: {
            HStack(spacing: 12) {
                ZStack {
                    Circle().strokeBorder(selected ? FlintBrand.emberText : FlintBrand.controlBorder, lineWidth: 1.5)
                        .frame(width: 20, height: 20)
                    Circle().fill(selected ? FlintBrand.emberText : .clear).frame(width: 10, height: 10)
                }
                .accessibilityHidden(true)
                let large = typeSize.isAccessibilitySize
                VStack(alignment: .leading, spacing: large ? 6 : 2) {
                    Text(title(for: level))
                        .font(FlintFont.text(15, weight: .semibold, relativeTo: .headline))
                        .foregroundStyle(FlintBrand.bone)
                    Text(hint(for: level))
                        .font(FlintFont.text(13, relativeTo: .subheadline))
                        .foregroundStyle(FlintBrand.mist)
                        .fixedSize(horizontal: false, vertical: true)
                    if large { levelBadge(level, selected: selected) }
                }
                .multilineTextAlignment(.leading)
                Spacer(minLength: 8)
                if !large { levelBadge(level, selected: selected) }
            }
            .padding(14)
            .frame(maxWidth: .infinity, minHeight: 62, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(selected ? FlintBrand.ember.opacity(0.10) : FlintBrand.card))
            .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(selected ? FlintBrand.emberText.opacity(0.7) : FlintBrand.border, lineWidth: selected ? 1.5 : 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    static func levelBadgeCornerRadius(accessibilitySize: Bool) -> CGFloat {
        accessibilitySize ? 12 : 999
    }

    private func levelBadge(_ level: BreakLevel, selected: Bool) -> some View {
        let ax = typeSize.isAccessibilitySize
        let shape = RoundedRectangle(cornerRadius: Self.levelBadgeCornerRadius(accessibilitySize: ax), style: .continuous)
        return Text(badge(for: level))
            .font(FlintFont.text(11, weight: .semibold, relativeTo: .caption2))
            .foregroundStyle(selected ? FlintBrand.emberText : FlintBrand.mist)
            .multilineTextAlignment(.leading)
            .padding(.horizontal, 8)
            .padding(.vertical, ax ? 4 : 0)
            .frame(minHeight: 24)
            .background(shape.fill(selected ? FlintBrand.ember.opacity(0.18) : FlintBrand.bone(0.06)))
            .fixedSize(horizontal: !ax, vertical: true)
    }

    private func title(for level: BreakLevel) -> String {
        switch level {
        case .easy: "Easy"
        case .harder: "Harder"
        case .hardcore: "Hardcore"
        }
    }

    private func hint(for level: BreakLevel) -> String {
        switch level {
        case .easy: "Stop any time."
        case .harder: "Wait, then confirm to stop early."
        case .hardcore: "No breaks. Runs until the set end unless you use Emergency Pass."
        }
    }

    private func badge(for level: BreakLevel) -> String {
        switch level {
        case .easy: "Flexible"
        case .harder: "Recommended"
        case .hardcore: "Free in Flint"
        }
    }

    private var typingChallengeLockedOn: Bool {
        !FlintTypingChallengePreference.canDisable(activeSession: vm.active)
    }

    private var harderTypingChallengeRow: some View {
        let locked = typingChallengeLockedOn
        return FlintCard(radius: 16, padding: EdgeInsets(top: 12, leading: 14, bottom: 12, trailing: 14)) {
            VStack(alignment: .leading, spacing: 6) {
                Toggle(isOn: Binding(
                    get: { locked ? true : harderTypingChallengeEnabled },
                    set: { next in
                        guard next || !locked else { return }
                        harderTypingChallengeEnabled = next
                    }
                )) {
                    Text("Add a typing check to end early")
                        .font(FlintFont.text(14, weight: .semibold, relativeTo: .subheadline))
                        .foregroundStyle(FlintBrand.bone)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .toggleStyle(EmberToggleStyle())
                .frame(minHeight: 44)
                .disabled(locked)
                .accessibilityIdentifier("startFocus.typingChallenge")
                .accessibilityHint(
                    locked
                        ? "Locked on while your Harder session is running."
                        : "After the Harder wait, type a short phrase before ending early."
                )

                if locked {
                    Text("Locked on while your Harder session is running.")
                        .font(FlintFont.text(12))
                        .foregroundStyle(FlintBrand.emberText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func note(for level: BreakLevel) -> String {
        switch level {
        case .easy: "You can end this session whenever you like."
        case .harder: "You can still stop early, after a wait: 1 minute the first time, then 5, then 15. Going back from the wait doesn't count."
        case .hardcore: "To end Hardcore early, use an available Emergency Pass in You. App deletion is restricted only if you opted in and iOS applies the restriction. You can revoke Screen Time access in Settings."
        }
    }
}

/// Group selection chip: two overlapping real icons and the name.
struct GroupChipButtonStyle: ButtonStyle {
    var selected = false
    @Environment(\.dynamicTypeSize) private var typeSize
    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: typeSize.isAccessibilitySize ? 18 : 22, style: .continuous)
        configuration.label
            .foregroundStyle(FlintBrand.bone)
            .padding(.leading, 8)
            .padding(.trailing, 14)
            .padding(.vertical, typeSize.isAccessibilitySize ? 8 : 6)
            .frame(minHeight: 44)
            .background(shape.fill(selected ? FlintBrand.ember.opacity(0.14) : FlintBrand.card))
            .overlay(shape.strokeBorder(selected ? FlintBrand.emberText.opacity(0.75) : FlintBrand.controlBorder.opacity(0.7)))
            .contentShape(shape)
            .opacity(configuration.isPressed ? 0.7 : 1)
    }
}

private struct GroupBlockedSheetItem: Identifiable {
    let id = UUID()
    let presentation: RuleDeletionGuardPresentation
}
