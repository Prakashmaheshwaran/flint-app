import SwiftUI
import UIKit
import FlintCore

/// Monotonic duration-extension sheet for an active timed, non-Pomodoro focus session
/// (Block List or Allow List across Easy, Harder, and Hardcore).
///
/// Reuses `RuleNumberEntry` for custom whole-minute entry with a non-optional `Int` seed
/// matching `draft.original` (`canEdit == true`), enforces calendar- and DST-aware 23h 59m
/// headroom via `FlintSessionExtensionMath`, uses zero raw `FlintBrand.ember` on Light ground,
/// and posts transition-only VoiceOver announcements (no per-second timer chatter).
struct ExtendSessionSheet: View {
    @ObservedObject var vm: SessionViewModel
    let expectedSessionID: String
    let onClose: () -> Void

    @State private var selectedMinutes: Int?
    @State private var customEntryValue: Int = 15
    @State private var customEntryDraft: RuleNumberDraft?
    @State private var inlineError: String?
    @Environment(\.dynamicTypeSize) private var typeSize

    private static let presets = [15, 30, 60]

    init(
        vm: SessionViewModel,
        expectedSessionID: String,
        onClose: @escaping () -> Void
    ) {
        self.vm = vm
        self.expectedSessionID = expectedSessionID
        self.onClose = onClose

        let initialMax: Int
        if let active = vm.active {
            initialMax = FlintSessionExtensionMath.maxAddableMinutes(for: active, clock: vm.sessionClock)
        } else {
            initialMax = 0
        }
        let defaultSelection: Int?
        if initialMax >= 15 {
            defaultSelection = 15
        } else if initialMax >= 1 {
            defaultSelection = initialMax
        } else {
            defaultSelection = nil
        }
        _selectedMinutes = State(initialValue: defaultSelection)
        _customEntryValue = State(initialValue: defaultSelection ?? 1)
    }

    private var activeSession: FlintActiveSession? {
        vm.active
    }

    private var maxAddableMinutes: Int {
        guard let active = activeSession else { return 0 }
        return FlintSessionExtensionMath.maxAddableMinutes(for: active, clock: vm.sessionClock)
    }

    private var effectiveSelectedMinutes: Int? {
        guard let minutes = selectedMinutes, minutes >= 1, minutes <= maxAddableMinutes else {
            return nil
        }
        return minutes
    }

    private var canCommit: Bool {
        effectiveSelectedMinutes != nil
    }

    private var primaryButtonTitle: String {
        if let minutes = effectiveSelectedMinutes {
            return "Extend by \(minutes) min"
        }
        return "Extend session"
    }

    private var preview: FlintSessionExtensionPreview? {
        guard let active = activeSession, let minutes = effectiveSelectedMinutes else {
            return nil
        }
        return FlintSessionExtensionMath.previewEnd(
            for: active,
            additionalMinutes: minutes,
            clock: vm.sessionClock
        )
    }

    private var customButtonTitle: String {
        if let minutes = effectiveSelectedMinutes, !Self.presets.contains(minutes) {
            return "Custom: \(minutes) min"
        }
        return "Custom minutes"
    }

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
                        VStack(alignment: .leading, spacing: 18) {
                            if let active = activeSession {
                                previewCard(for: active)
                                    .padding(.horizontal, gutter)
                                    .padding(.top, 12)

                                presetPills
                                    .padding(.horizontal, gutter)

                                customMinutesButton
                                    .padding(.horizontal, gutter)

                                breakLevelNotice(for: active)
                                    .padding(.horizontal, gutter)

                                if let inlineError {
                                    Text(inlineError)
                                        .font(FlintFont.text(13, weight: .semibold, relativeTo: .subheadline))
                                        .foregroundStyle(FlintBrand.danger)
                                        .fixedSize(horizontal: false, vertical: true)
                                        .accessibilityIdentifier("extend.error")
                                        .padding(.horizontal, gutter)
                                }

                                if typeSize.isAccessibilitySize {
                                    footer
                                        .padding(.horizontal, gutter)
                                        .padding(.top, 6)
                                }
                            }
                        }
                        .padding(.bottom, 20)
                    }
                    .accessibilityIdentifier("extend.scroll")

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
        .sheet(item: $customEntryDraft) { draft in
            RuleNumberEntry(
                draft: draft,
                title: "Add minutes",
                unit: .minutes,
                editable: true,
                value: $customEntryValue
            )
        }
        .onChange(of: customEntryValue) { updated in
            guard customEntryDraft != nil || updated != selectedMinutes else { return }
            if updated >= 1 && updated <= maxAddableMinutes {
                selectedMinutes = updated
                inlineError = nil
            }
        }
    }

    private var headerRow: some View {
        let titleView = Text("Extend session")
            .font(FlintFont.display(26, relativeTo: .title2))
            .foregroundStyle(FlintBrand.bone)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(.isHeader)
            .accessibilityIdentifier("extend.title")
        let closeButton = Button(action: onClose) {
            Image(systemName: "xmark").font(.system(size: 15, weight: .semibold))
        }
        .buttonStyle(CircleIconButtonStyle(size: 44, filled: true))
        .accessibilityLabel("Close")
        .accessibilityIdentifier("extend.close")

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

    private func previewCard(for active: FlintActiveSession) -> some View {
        let currentEnd = preview?.currentEnd
            ?? active.stableLogicalEnd(clock: vm.sessionClock)
            ?? active.endsAt
            ?? vm.sessionClock.now()
        let currentTimeText = Self.formattedTime(currentEnd, calendar: vm.sessionClock.calendar())
        let newTimeText: String = {
            guard let preview else { return currentTimeText }
            let base = Self.formattedTime(preview.newEnd, calendar: vm.sessionClock.calendar())
            return preview.crossesMidnight ? "Tomorrow, \(base)" : base
        }()
        let crossesMidnight = preview?.crossesMidnight == true
        let subline: String = {
            guard let minutes = effectiveSelectedMinutes, let preview else {
                return "This session is already at the 23h 59m maximum."
            }
            return "+\(minutes) min · \(Self.formattedRemaining(preview.newRemaining)) total left"
        }()
        let accessibilitySummary: String = {
            guard let minutes = effectiveSelectedMinutes else {
                return "Current end \(currentTimeText). This session is already at the 23h 59m maximum."
            }
            let unit = minutes == 1 ? "minute" : "minutes"
            let nextDayNote = crossesMidnight ? " Next day." : ""
            return "Current end \(currentTimeText). New end \(newTimeText), adding \(minutes) \(unit).\(nextDayNote)"
        }()

        let currentColumn = VStack(alignment: .leading, spacing: 2) {
            Text("CURRENT END")
                .flintEyebrow()
                .fixedSize(horizontal: false, vertical: true)
            Text(currentTimeText)
                .font(FlintFont.display(22, relativeTo: .title3))
                .monospacedDigit()
                .foregroundStyle(FlintBrand.mist)
                .fixedSize(horizontal: false, vertical: true)
        }

        let newColumn = VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text("NEW END")
                    .flintEyebrow()
                    .fixedSize(horizontal: false, vertical: true)
                if crossesMidnight {
                    Text("Next day")
                        .font(FlintFont.text(11, weight: .semibold, relativeTo: .caption2))
                        .foregroundStyle(FlintBrand.emberText)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(FlintBrand.bone(0.06)))
                        .overlay(Capsule().strokeBorder(FlintBrand.border))
                }
            }
            Text(newTimeText)
                .font(FlintFont.display(22, relativeTo: .title3))
                .monospacedDigit()
                .foregroundStyle(FlintBrand.bone)
                .fixedSize(horizontal: false, vertical: true)
        }

        return FlintCard(radius: 20, padding: EdgeInsets(top: 16, leading: 16, bottom: 16, trailing: 16)) {
            VStack(alignment: .leading, spacing: 12) {
                if typeSize.isAccessibilitySize {
                    VStack(alignment: .leading, spacing: 10) {
                        currentColumn
                        newColumn
                    }
                } else {
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .center, spacing: 12) {
                            currentColumn
                            Image(systemName: "arrow.right")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(FlintBrand.emberText)
                                .accessibilityHidden(true)
                            newColumn
                            Spacer(minLength: 0)
                        }
                        VStack(alignment: .leading, spacing: 10) {
                            currentColumn
                            newColumn
                        }
                    }
                }

                Text(subline)
                    .font(FlintFont.text(13, weight: .medium, relativeTo: .subheadline))
                    .foregroundStyle(FlintBrand.mist)
                    .monospacedDigit()
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilitySummary)
        .accessibilityIdentifier("extend.preview.card")
    }

    private var presetPills: some View {
        let columnCount = typeSize.isAccessibilitySize ? 1 : 3
        let columns = Array(repeating: GridItem(.flexible(), spacing: 8), count: columnCount)
        return LazyVGrid(columns: columns, spacing: 8) {
            ForEach(Self.presets, id: \.self) { preset in
                let disabled = preset > maxAddableMinutes
                let isSelected = effectiveSelectedMinutes == preset
                Button {
                    selectedMinutes = preset
                    inlineError = nil
                } label: {
                    Text("+\(preset) min")
                }
                .buttonStyle(ChipButtonStyle(selected: isSelected, height: 44, stretch: true))
                .opacity(disabled ? 0.45 : 1)
                .disabled(disabled)
                .accessibilityIdentifier("extend.preset.\(preset)")
                .accessibilityAddTraits(isSelected ? .isSelected : [])
                .accessibilityHint(
                    disabled
                        ? "Exceeds the 23h 59m maximum."
                        : "Selects \(preset) additional minutes."
                )
            }
        }
    }

    private var customMinutesButton: some View {
        let disabled = maxAddableMinutes < 1
        return Button {
            guard maxAddableMinutes >= 1 else { return }
            let seed = min(max(effectiveSelectedMinutes ?? 15, 1), maxAddableMinutes)
            customEntryValue = seed
            customEntryDraft = RuleNumberDraft(original: seed, range: 1...maxAddableMinutes, step: 1)
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "slider.horizontal.3")
                    .font(.system(size: 14, weight: .semibold))
                    .accessibilityHidden(true)
                Text(customButtonTitle)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(GhostButtonStyle(tint: FlintBrand.emberText, height: 44))
        .disabled(disabled)
        .accessibilityIdentifier("extend.custom.button")
        .accessibilityHint(
            disabled
                ? "This session is already at the 23h 59m maximum."
                : "Enter a custom whole number of minutes to add."
        )
    }

    @ViewBuilder
    private func breakLevelNotice(for active: FlintActiveSession) -> some View {
        switch active.breakLevel {
        case .hardcore:
            Label {
                Text("Hardcore sessions can't be shortened once extended. Only Emergency Pass can end it early.")
                    .font(FlintFont.text(13, weight: .medium, relativeTo: .footnote))
                    .foregroundStyle(FlintBrand.mist)
                    .fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: "lock.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(FlintBrand.emberText)
                    .accessibilityHidden(true)
            }
            .accessibilityIdentifier("extend.warning")
        case .harder:
            Label {
                Text("Extended time can't be shortened later. Stopping early still requires the Harder wait.")
                    .font(FlintFont.text(13, weight: .medium, relativeTo: .footnote))
                    .foregroundStyle(FlintBrand.mist)
                    .fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: "hourglass")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(FlintBrand.emberText)
                    .accessibilityHidden(true)
            }
            .accessibilityIdentifier("extend.warning")
        case .easy:
            Text("Adds time to this session. You can still stop whenever you like.")
                .flintSecondary(13)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("extend.warning")
        }
    }

    static let maxDurationReachedHint = "This session is already at the 23h 59m maximum."

    static func commitButtonAccessibilityHint(canCommit: Bool) -> String {
        canCommit ? "" : maxDurationReachedHint
    }

    private var footer: some View {
        VStack(spacing: 8) {
            Button(action: commitExtension) {
                Text(primaryButtonTitle)
            }
            .buttonStyle(BoneButtonStyle(height: 52))
            .disabled(!canCommit)
            .accessibilityIdentifier("extend.commit.button")
            .accessibilityHint(Self.commitButtonAccessibilityHint(canCommit: canCommit))

            Button("Cancel", action: onClose)
                .buttonStyle(QuietButtonStyle())
                .accessibilityIdentifier("extend.cancel.button")
        }
    }

    struct CommitResolution: Equatable {
        var shouldDismiss: Bool
        var inlineError: String?
        var announcement: String?
    }

    static func resolveCommit(
        outcome: FlintSessionExtendOutcome,
        activeAfterCommit: Bool,
        clock: FlintClock
    ) -> CommitResolution {
        switch outcome {
        case let .extended(extended, _, addedMinutes):
            let calendar = clock.calendar()
            let now = clock.now()
            let end = extended.stableLogicalEnd(clock: clock) ?? extended.endsAt ?? now
            let timeText = Self.formattedTime(end, calendar: calendar)
            let spokenEnd = calendar.isDate(end, inSameDayAs: now) ? timeText : "tomorrow, \(timeText)"
            let unit = addedMinutes == 1 ? "minute" : "minutes"
            return .init(
                shouldDismiss: true,
                inlineError: nil,
                announcement: "Session extended by \(addedMinutes) \(unit). New end time \(spokenEnd)."
            )
        case .sessionEnded, .noActiveSession:
            return .init(shouldDismiss: true, inlineError: nil, announcement: "This session ended.")
        case .sessionChanged:
            return .init(shouldDismiss: true, inlineError: nil, announcement: "Session updated.")
        case .recoverySuspended:
            if !activeAfterCommit {
                return .init(
                    shouldDismiss: true,
                    inlineError: nil,
                    announcement: SessionViewModel.recoverySuspendedSessionEndedAnnouncement
                )
            }
            let message = SessionViewModel.recoverySuspendedFallbackErrorText
            return .init(shouldDismiss: false, inlineError: message, announcement: message)
        case .nonPositiveDuration, .durationCapExceeded, .openEndedSession, .notAllowedForPomodoro,
             .ordinaryBreakActive, .removalGuardOffPending, .notAuthorized,
             .transitionBusy, .armingFailed, .unavailable:
            let message = SessionViewModel.extendErrorText(for: outcome)
            return .init(shouldDismiss: false, inlineError: message, announcement: message)
        }
    }

    private func commitExtension() {
        guard let minutes = effectiveSelectedMinutes else {
            let message = SessionViewModel.extendErrorText(for: .nonPositiveDuration)
            inlineError = message
            UIAccessibility.post(notification: .announcement, argument: message)
            return
        }
        inlineError = nil
        let outcome = vm.extendActiveSession(expectedSessionID: expectedSessionID, additionalMinutes: minutes)
        let resolution = Self.resolveCommit(
            outcome: outcome,
            activeAfterCommit: vm.active != nil,
            clock: vm.sessionClock
        )
        inlineError = resolution.inlineError
        if let announcement = resolution.announcement {
            UIAccessibility.post(notification: .announcement, argument: announcement)
        }
        if resolution.shouldDismiss {
            onClose()
        }
    }

    static func formattedTime(_ date: Date, calendar: Calendar) -> String {
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateStyle = .none
        formatter.timeStyle = .short
        return formatter.string(from: date)
    }

    static func formattedRemaining(_ seconds: TimeInterval) -> String {
        let totalMinutes = max(1, Int((seconds / 60).rounded()))
        let hours = totalMinutes / 60
        let minutes = totalMinutes % 60
        if hours > 0 && minutes > 0 {
            return "\(hours) hr \(minutes) min"
        }
        if hours > 0 {
            return "\(hours) hr"
        }
        return "\(minutes) min"
    }
}
