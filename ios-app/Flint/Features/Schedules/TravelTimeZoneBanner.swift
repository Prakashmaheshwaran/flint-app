import SwiftUI
import UIKit
import FlintCore

/// Pure copy, formatting, and VoiceOver helpers for Traveling Time-Zone Shift Guidance.
/// Delegates city and spoken time-zone formatting to `FlintTimeZoneFormatting` so banner,
/// sheet, Sleep, and Limit surfaces always produce identical city names and spoken strings
/// with zero raw `"/"` or `"_"` characters.
enum FlintTimeZonePresentation {
    struct OutcomeFeedback: Equatable {
        let message: String
        let announcement: String
        let isError: Bool
        let shouldDismissSheet: Bool
    }

    static func displayCityName(_ timeZoneID: String) -> String {
        FlintTimeZoneFormatting.displayCityName(timeZoneID)
    }

    static func spokenTimeZoneName(_ timeZoneID: String, locale: Locale = .current) -> String {
        FlintTimeZoneFormatting.spokenName(timeZoneID, locale: locale)
    }

    static func bannerTitle(for mismatch: FlintTravelTimeZoneSummary.Mismatch) -> String {
        let city = displayCityName(mismatch.currentTimeZoneID)
        return city.isEmpty ? "Time zone changed" : "Time zone changed to \(city)"
    }

    static func bannerTitleAccessibilityLabel(
        for mismatch: FlintTravelTimeZoneSummary.Mismatch,
        locale: Locale = .current
    ) -> String {
        let spoken = spokenTimeZoneName(mismatch.currentTimeZoneID, locale: locale)
        return spoken.isEmpty ? "Time zone changed" : "Time zone changed to \(spoken)"
    }

    static func bannerBody(for mismatch: FlintTravelTimeZoneSummary.Mismatch) -> String {
        let currentCity = displayCityName(mismatch.currentTimeZoneID)
        let count = mismatch.totalCount
        let rulePhrase = count == 1 ? "1 rule still follows" : "\(count) rules still follow"
        if let savedID = mismatch.singleSavedTimeZoneID {
            let savedCity = displayCityName(savedID)
            return "Your iPhone is in \(currentCity) time. \(rulePhrase) \(savedCity) time. Active sessions, cooldowns, and Emergency Pass always keep real elapsed time."
        }
        return "Your iPhone is in \(currentCity) time. \(rulePhrase) earlier time zones. Active sessions, cooldowns, and Emergency Pass always keep real elapsed time."
    }

    static func bannerBodyAccessibilityLabel(
        for mismatch: FlintTravelTimeZoneSummary.Mismatch,
        locale: Locale = .current
    ) -> String {
        let spokenCurrent = spokenTimeZoneName(mismatch.currentTimeZoneID, locale: locale)
        let count = mismatch.totalCount
        let rulePhrase = count == 1 ? "1 rule still follows" : "\(count) rules still follow"
        if let savedID = mismatch.singleSavedTimeZoneID {
            let spokenSaved = spokenTimeZoneName(savedID, locale: locale)
            return "Your iPhone is in \(spokenCurrent). \(rulePhrase) \(spokenSaved). Active sessions, cooldowns, and Emergency Pass always keep real elapsed time."
        }
        return "Your iPhone is in \(spokenCurrent). \(rulePhrase) earlier time zones. Active sessions, cooldowns, and Emergency Pass always keep real elapsed time."
    }

    static func bannerPrimaryActionTitle(for mismatch: FlintTravelTimeZoneSummary.Mismatch) -> String {
        mismatch.eligibleRules.isEmpty ? "Review rules" : "Review & update idle rules"
    }

    static func dismissAccessibilityLabel(
        for currentTimeZoneID: String,
        locale: Locale = .current
    ) -> String {
        let spoken = spokenTimeZoneName(currentTimeZoneID, locale: locale)
        return spoken.isEmpty
            ? "Dismiss time zone notice"
            : "Dismiss time zone notice for \(spoken)"
    }

    static let sheetTitle = "Time zone check"

    static let sheetLeadCopy =
        "Schedules and daily limits keep the time zone they were saved in until you update them. Active blocks and today’s limits stay locked."

    static let unavailableMessage =
        "Couldn’t update schedules right now. Your saved rules weren’t changed."

    static func editDelayNotice(for state: FlintEditDelayReadState) -> String? {
        switch state {
        case .absent:
            return nil
        case let .loaded(config):
            guard config.duration.isArmed else { return nil }
            return "Edit Delay is on. Updates will wait \(config.duration.label) before taking effect."
        case .unavailable:
            return "Edit Delay storage is unavailable right now. Updates are paused so your saved rules stay protected."
        }
    }

    static func readySectionHeader(currentTimeZoneID: String) -> String {
        let city = displayCityName(currentTimeZoneID)
        return city.isEmpty ? "Ready to update" : "Ready to update to \(city) time"
    }

    static let lockedSectionHeader = "Staying on saved time for now"

    static func confirmButtonTitle(
        selectedCount: Int,
        currentTimeZoneID: String,
        editDelayState: FlintEditDelayReadState
    ) -> String {
        let count = max(0, selectedCount)
        let noun = count == 1 ? "schedule" : "schedules"
        if editDelayState.isArmedOrUnavailable {
            return "Queue update for \(count) idle \(noun)"
        }
        let city = displayCityName(currentTimeZoneID)
        return "Update \(count) idle \(noun) to \(city) time"
    }

    static func eligibleRuleSubtitle(_ rule: FlintTimeZoneMismatchRule) -> String {
        "Currently \(displayCityName(rule.savedTimeZoneID)) time"
    }

    static func eligibleRuleAccessibilityLabel(
        _ rule: FlintTimeZoneMismatchRule,
        locale: Locale = .current
    ) -> String {
        let name = FlintDisplayText.trimmedName(rule.name, fallback: "Schedule")
        let spoken = spokenTimeZoneName(rule.savedTimeZoneID, locale: locale)
        return "\(name), currently \(spoken)"
    }

    static func lockedRuleReason(_ rule: FlintTimeZoneMismatchRule) -> String {
        let savedCity = displayCityName(rule.savedTimeZoneID)
        switch rule.disposition {
        case .idleEligible:
            return "Currently \(savedCity) time"
        case .lockedActiveWindow:
            return "Active now · stays on \(savedCity) time until this block ends"
        case .lockedPendingChange:
            return "Pending change in progress · update after it finishes"
        case .lockedDailyMetering:
            switch rule.kind {
            case .openLimit:
                return "Open limit · resets at midnight in \(savedCity) time today. Today’s used opens are never reset."
            case .dailyLimit, .schedule, .sleep:
                return "Daily limit · resets at midnight in \(savedCity) time today. Today’s used time is never reset."
            }
        }
    }

    static func lockedRuleAccessibilityLabel(
        _ rule: FlintTimeZoneMismatchRule,
        locale: Locale = .current
    ) -> String {
        let fallback = rule.kind == .dailyLimit ? "Daily limit" : (rule.kind == .openLimit ? "Open limit" : "Schedule")
        let name = FlintDisplayText.trimmedName(rule.name, fallback: fallback)
        let spoken = spokenTimeZoneName(rule.savedTimeZoneID, locale: locale)
        switch rule.disposition {
        case .idleEligible:
            return "\(name), currently \(spoken)."
        case .lockedActiveWindow:
            return "\(name). Active now. Stays on \(spoken) until this block ends."
        case .lockedPendingChange:
            return "\(name). Pending change in progress. Update after it finishes."
        case .lockedDailyMetering:
            switch rule.kind {
            case .openLimit:
                return "\(name). Open limit. Resets at midnight in \(spoken) today. Today’s used opens are never reset."
            case .dailyLimit, .schedule, .sleep:
                return "\(name). Daily limit. Resets at midnight in \(spoken) today. Today’s used time is never reset."
            }
        }
    }

    static func outcomeFeedback(
        for outcome: FlintTimeZoneRebaseOutcome,
        locale: Locale = .current
    ) -> OutcomeFeedback {
        switch outcome {
        case let .updated(updatedIDs, skipped, targetTimeZoneID):
            let updatedCount = updatedIDs.count
            let becameActiveCount = skipped.filter { $0.reason == .becameActive }.count
            if becameActiveCount > 0 {
                let text = "Updated \(updatedCount). \(becameActiveCount) became active and stayed on saved time."
                return OutcomeFeedback(message: text, announcement: text, isError: false, shouldDismissSheet: false)
            }
            if !skipped.isEmpty {
                let text = "Updated \(updatedCount). \(skipped.count) stayed on saved time."
                return OutcomeFeedback(message: text, announcement: text, isError: false, shouldDismissSheet: false)
            }
            let noun = updatedCount == 1 ? "schedule" : "schedules"
            let spokenZone = spokenTimeZoneName(targetTimeZoneID, locale: locale)
            let text = "Updated \(updatedCount) \(noun) to \(spokenZone)."
            return OutcomeFeedback(message: text, announcement: text, isError: false, shouldDismissSheet: true)

        case let .queued(queuedIDs, skipped, _, delaySeconds, _):
            let queuedCount = queuedIDs.count
            let noun = queuedCount == 1 ? "schedule" : "schedules"
            let remaining = FlintEditDelayFormatting.spokenRemaining(delaySeconds)
            let becameActiveCount = skipped.filter { $0.reason == .becameActive }.count
            var text = "Edit Delay started for \(queuedCount) \(noun). Ready in \(remaining)."
            if becameActiveCount > 0 {
                text += " \(becameActiveCount) became active and stayed on saved time."
                return OutcomeFeedback(message: text, announcement: text, isError: false, shouldDismissSheet: false)
            }
            if !skipped.isEmpty {
                text += " \(skipped.count) stayed on saved time."
                return OutcomeFeedback(message: text, announcement: text, isError: false, shouldDismissSheet: false)
            }
            return OutcomeFeedback(message: text, announcement: text, isError: false, shouldDismissSheet: true)

        case let .noEligibleRules(skipped):
            let becameActiveCount = skipped.filter { $0.reason == .becameActive }.count
            if becameActiveCount > 0 {
                let text = becameActiveCount == 1
                    ? "1 schedule became active and stayed on saved time."
                    : "\(becameActiveCount) schedules became active and stayed on saved time."
                return OutcomeFeedback(message: text, announcement: text, isError: true, shouldDismissSheet: false)
            }
            let text = unavailableMessage
            return OutcomeFeedback(message: text, announcement: text, isError: true, shouldDismissSheet: false)

        case let .failed(message, _):
            return OutcomeFeedback(message: message, announcement: message, isError: true, shouldDismissSheet: false)

        case .unavailable, .interactiveOriginRequired:
            let text = unavailableMessage
            return OutcomeFeedback(message: text, announcement: text, isError: true, shouldDismissSheet: false)
        }
    }
}

/// Calm local-only time-zone guidance banner displayed in `SchedulesView` and `ScheduleWeekView`.
struct TravelTimeZoneBanner: View {
    let mismatch: FlintTravelTimeZoneSummary.Mismatch
    let onReview: () -> Void
    let onDismiss: () -> Void

    @Environment(\.locale) private var locale
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        FlintCard(radius: 20, padding: EdgeInsets(top: 14, leading: 16, bottom: 14, trailing: 16)) {
            VStack(alignment: .leading, spacing: 10) {
                Label(FlintTimeZonePresentation.bannerTitle(for: mismatch), systemImage: "globe")
                    .font(FlintFont.text(15, weight: .semibold, relativeTo: .headline))
                    .foregroundStyle(FlintBrand.emberText)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel(FlintTimeZonePresentation.bannerTitleAccessibilityLabel(for: mismatch, locale: locale))

                Text(FlintTimeZonePresentation.bannerBody(for: mismatch))
                    .flintSecondary(14)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel(FlintTimeZonePresentation.bannerBodyAccessibilityLabel(for: mismatch, locale: locale))

                ViewThatFits(in: .horizontal) {
                    if !typeSize.isAccessibilitySize {
                        HStack(spacing: 10) {
                            reviewButton(stretch: false).fixedSize()
                            dismissButton(stretch: false).fixedSize()
                            Spacer(minLength: 0)
                        }
                    }
                    VStack(alignment: .leading, spacing: 10) {
                        reviewButton(stretch: true)
                        dismissButton(stretch: true)
                    }
                }
                .padding(.top, 2)
            }
        }
        .accessibilityIdentifier("rules.timezone.banner")
    }

    private func reviewButton(stretch: Bool) -> some View {
        Button(action: onReview) {
            Text(FlintTimeZonePresentation.bannerPrimaryActionTitle(for: mismatch))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: stretch ? .infinity : nil)
        }
        .buttonStyle(GhostButtonStyle(tint: FlintBrand.emberText, height: 44))
        .accessibilityIdentifier("rules.timezone.banner.review")
    }

    private func dismissButton(stretch: Bool) -> some View {
        Button(action: onDismiss) {
            Text("Dismiss")
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: stretch ? .infinity : nil)
        }
        .buttonStyle(GhostButtonStyle(tint: FlintBrand.mist, height: 44))
        .accessibilityLabel(
            FlintTimeZonePresentation.dismissAccessibilityLabel(
                for: mismatch.currentTimeZoneID,
                locale: locale
            )
        )
        .accessibilityIdentifier("rules.timezone.banner.dismiss")
    }
}

/// Interactive `"Time zone check"` review sheet allowing explicit opt-in rebase of strictly idle
/// recurring schedules while clearly explaining why active windows, pending changes, and today's
/// daily/open limits remain locked on saved time.
struct TravelTimeZoneSheet: View {
    let mismatch: FlintTravelTimeZoneSummary.Mismatch
    let editDelayState: FlintEditDelayReadState
    let onRebase: ([String], TimeZone) -> FlintTimeZoneRebaseOutcome

    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale
    @State private var selectedIDs: Set<String>
    @State private var feedback: FlintTimeZonePresentation.OutcomeFeedback?

    init(
        mismatch: FlintTravelTimeZoneSummary.Mismatch,
        editDelayState: FlintEditDelayReadState,
        onRebase: @escaping ([String], TimeZone) -> FlintTimeZoneRebaseOutcome
    ) {
        self.mismatch = mismatch
        self.editDelayState = editDelayState
        self.onRebase = onRebase
        _selectedIDs = State(initialValue: Set(mismatch.eligibleRules.map(\.id)))
    }

    private var orderedSelectedIDs: [String] {
        mismatch.eligibleRules.map(\.id).filter { selectedIDs.contains($0) }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    Text(FlintTimeZonePresentation.sheetLeadCopy)
                        .flintSecondary(14)
                        .fixedSize(horizontal: false, vertical: true)

                    if let notice = FlintTimeZonePresentation.editDelayNotice(for: editDelayState) {
                        FlintCard(radius: 16, padding: EdgeInsets(top: 12, leading: 14, bottom: 12, trailing: 14)) {
                            Label(notice, systemImage: "hourglass")
                                .font(FlintFont.text(14, weight: .semibold, relativeTo: .subheadline))
                                .foregroundStyle(FlintBrand.emberText)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .accessibilityIdentifier("rules.timezone.sheet.editDelayNotice")
                    }

                    if let feedback {
                        FlintCard(radius: 16, padding: EdgeInsets(top: 12, leading: 14, bottom: 12, trailing: 14)) {
                            Text(feedback.message)
                                .font(FlintFont.text(14, weight: .semibold, relativeTo: .subheadline))
                                .foregroundStyle(feedback.isError ? FlintBrand.emberText : FlintBrand.bone)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .accessibilityIdentifier("rules.timezone.sheet.feedback")
                    }

                    if !mismatch.eligibleRules.isEmpty {
                        eligibleSection
                    }

                    if !mismatch.lockedRules.isEmpty {
                        lockedSection
                    }
                }
                .padding(.horizontal, 18)
                .padding(.top, 12)
                .padding(.bottom, 28)
            }
            .background(FlintGroundBackground(fadeHeight: 220, glow: 0.10))
            .navigationTitle(FlintTimeZonePresentation.sheetTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .foregroundStyle(FlintBrand.emberText)
                        .frame(minHeight: 44)
                }
            }
        }
        .onChange(of: mismatch.eligibleRules.map(\.id)) { eligibleIDs in
            selectedIDs = selectedIDs.intersection(Set(eligibleIDs))
        }
    }

    private var eligibleSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(FlintTimeZonePresentation.readySectionHeader(currentTimeZoneID: mismatch.currentTimeZoneID))
                .flintSection()
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)

            FlintCard(radius: 20, padding: EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16)) {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(mismatch.eligibleRules.enumerated()), id: \.element.id) { index, rule in
                        if index > 0 {
                            FlintHairline().accessibilityHidden(true)
                        }
                        eligibleRow(rule)
                    }
                }
            }

            let selectedCount = orderedSelectedIDs.count
            Button {
                confirmUpdate()
            } label: {
                Text(
                    FlintTimeZonePresentation.confirmButtonTitle(
                        selectedCount: selectedCount,
                        currentTimeZoneID: mismatch.currentTimeZoneID,
                        editDelayState: editDelayState
                    )
                )
            }
            .buttonStyle(BoneButtonStyle(height: 52))
            .disabled(selectedCount == 0 || editDelayState == .unavailable)
            .accessibilityIdentifier("rules.timezone.sheet.confirm")
        }
    }

    private func eligibleRow(_ rule: FlintTimeZoneMismatchRule) -> some View {
        let isSelected = selectedIDs.contains(rule.id)
        let displayName = FlintDisplayText.trimmedName(rule.name, fallback: "Schedule")
        return Button {
            if isSelected {
                selectedIDs.remove(rule.id)
            } else {
                selectedIDs.insert(rule.id)
            }
        } label: {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(isSelected ? FlintBrand.emberText : FlintBrand.mist)
                    .padding(.top, 2)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(displayName)
                        .font(FlintFont.text(15, weight: .semibold, relativeTo: .headline))
                        .foregroundStyle(FlintBrand.bone)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(FlintTimeZonePresentation.eligibleRuleSubtitle(rule))
                        .flintSecondary(13)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel(FlintTimeZonePresentation.eligibleRuleAccessibilityLabel(rule, locale: locale))
        .accessibilityValue(isSelected ? "Selected" : "Not selected")
    }

    private var lockedSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(FlintTimeZonePresentation.lockedSectionHeader)
                .flintSection()
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)

            FlintCard(radius: 20, padding: EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16)) {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(mismatch.lockedRules.enumerated()), id: \.element.id) { index, rule in
                        if index > 0 {
                            FlintHairline().accessibilityHidden(true)
                        }
                        lockedRow(rule)
                    }
                }
            }
        }
    }

    private func lockedRow(_ rule: FlintTimeZoneMismatchRule) -> some View {
        let fallback = rule.kind == .dailyLimit ? "Daily limit" : (rule.kind == .openLimit ? "Open limit" : "Schedule")
        let displayName = FlintDisplayText.trimmedName(rule.name, fallback: fallback)
        return HStack(alignment: .top, spacing: 12) {
            Image(systemName: "lock.fill")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(FlintBrand.mist)
                .padding(.top, 3)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(displayName)
                    .font(FlintFont.text(15, weight: .semibold, relativeTo: .headline))
                    .foregroundStyle(FlintBrand.bone)
                    .fixedSize(horizontal: false, vertical: true)
                Text(FlintTimeZonePresentation.lockedRuleReason(rule))
                    .flintSecondary(13)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(FlintTimeZonePresentation.lockedRuleAccessibilityLabel(rule, locale: locale))
    }

    private func confirmUpdate() {
        let ids = orderedSelectedIDs
        guard !ids.isEmpty else { return }
        let targetZone = TimeZone(identifier: mismatch.currentTimeZoneID) ?? .current
        let outcome = onRebase(ids, targetZone)
        let result = FlintTimeZonePresentation.outcomeFeedback(for: outcome, locale: locale)
        UIAccessibility.post(notification: .announcement, argument: result.announcement)
        if result.shouldDismissSheet {
            dismiss()
        } else {
            feedback = result
        }
    }
}

/// Calm fallback if all mismatched rules align while the sheet is open.
struct TravelTimeZoneAlignedSheet: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 16) {
                Text("All saved schedules and daily limits already match your iPhone’s current time zone.")
                    .flintSecondary(14)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
            }
            .padding(20)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(FlintGroundBackground(fadeHeight: 220, glow: 0.10))
            .navigationTitle(FlintTimeZonePresentation.sheetTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .foregroundStyle(FlintBrand.emberText)
                        .frame(minHeight: 44)
                }
            }
        }
    }
}

/// Fail-closed fallback if rule storage becomes unreadable while the sheet is open.
struct TravelTimeZoneUnavailableSheet: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    FlintCard(radius: 16, padding: EdgeInsets(top: 14, leading: 16, bottom: 14, trailing: 16)) {
                        Label {
                            Text(FlintTimeZonePresentation.unavailableMessage)
                                .font(FlintFont.text(14, weight: .semibold, relativeTo: .subheadline))
                                .foregroundStyle(FlintBrand.danger)
                                .fixedSize(horizontal: false, vertical: true)
                        } icon: {
                            Image(systemName: "exclamationmark.triangle")
                                .foregroundStyle(FlintBrand.danger)
                                .accessibilityHidden(true)
                        }
                    }
                    .accessibilityIdentifier("rules.timezone.sheet.unavailable")
                }
                .padding(20)
                .frame(maxWidth: .infinity, alignment: .topLeading)
            }
            .background(FlintGroundBackground(fadeHeight: 220, glow: 0.10))
            .navigationTitle(FlintTimeZonePresentation.sheetTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .foregroundStyle(FlintBrand.emberText)
                        .frame(minHeight: 44)
                }
            }
        }
    }
}
