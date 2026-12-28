import SwiftUI
import FlintCore

/// Compact, pure companion card shown inside schedule and daily-limit editors.
/// Performs no I/O, storage reads, or mutations; callers supply resolved match names and actions.
struct RulePairingCard: View {
    enum Destination: Equatable, CaseIterable {
        case schedule
        case dailyLimit

        var singularLabel: String {
            switch self {
            case .schedule: return "schedule"
            case .dailyLimit: return "daily limit"
            }
        }

        var pluralLabel: String {
            switch self {
            case .schedule: return "schedules"
            case .dailyLimit: return "daily limits"
            }
        }

        var fallbackMatchName: String {
            switch self {
            case .schedule: return "Schedule"
            case .dailyLimit: return "Daily limit"
            }
        }
    }

    enum PresentationState: Equatable {
        case unavailable
        case matched
        case availableToCreate
        case informationalOnly
    }

    static let maxVisibleMatches = 3

    let destination: Destination
    let matches: [String]?
    let hasCategories: Bool
    let canCreate: Bool
    let create: () -> Void
    let retry: () -> Void

    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var retryTrigger = 0

    init(
        destination: Destination,
        matches: [String]?,
        hasCategories: Bool,
        canCreate: Bool,
        create: @escaping () -> Void,
        retry: @escaping () -> Void
    ) {
        self.destination = destination
        self.matches = matches
        self.hasCategories = hasCategories
        self.canCreate = canCreate
        self.create = create
        self.retry = retry
    }

    var resolvedMatches: [String] {
        guard let matches else { return [] }
        return matches.map { FlintDisplayText.trimmedName($0, fallback: destination.fallbackMatchName) }
    }

    var visibleMatches: [String] {
        Array(resolvedMatches.prefix(Self.maxVisibleMatches))
    }

    var overflowMatchCount: Int {
        max(0, resolvedMatches.count - Self.maxVisibleMatches)
    }

    var state: PresentationState {
        guard let matches else { return .unavailable }
        if !matches.isEmpty { return .matched }
        return canCreate ? .availableToCreate : .informationalOnly
    }

    var showsRetryButton: Bool {
        state == .unavailable
    }

    var showsCreateButton: Bool {
        state == .availableToCreate
    }

    var headingTitle: String {
        switch (state, destination) {
        case (.unavailable, .schedule):
            return "Schedules unavailable"
        case (.unavailable, .dailyLimit):
            return "Daily limits unavailable"
        case (.matched, .schedule):
            return resolvedMatches.count == 1 ? "Matching schedule" : "Matching schedules"
        case (.matched, .dailyLimit):
            return resolvedMatches.count == 1 ? "Matching daily limit" : "Matching daily limits"
        case (.availableToCreate, .schedule):
            return "Pair with a schedule"
        case (.availableToCreate, .dailyLimit):
            return "Pair with a daily limit"
        case (.informationalOnly, .schedule):
            return "Schedules"
        case (.informationalOnly, .dailyLimit):
            return "Daily limits"
        }
    }

    var bodyCopy: String {
        switch (state, destination) {
        case (.unavailable, .schedule):
            return "Flint can’t read your saved schedules right now. Any existing schedule may still apply."
        case (.unavailable, .dailyLimit):
            return "Flint can’t read your saved daily limits right now. Any existing daily limit may still apply."
        case (.matched, .schedule):
            return "Enabled schedules listed here may not be active right now. Schedules and daily limits keep their own end times, and a daily allowance counts for the whole day."
        case (.matched, .dailyLimit):
            return "Enabled daily limits listed here may not be active right now. Schedules and daily limits keep their own end times, and a daily allowance counts for the whole day."
        case (.availableToCreate, _), (.informationalOnly, _):
            return "Schedules and daily limits keep their own end times. A daily allowance counts for the whole day."
        }
    }

    var categoryNote: String? {
        guard state != .unavailable, hasCategories else { return nil }
        return "Includes a category. Flint can’t see which apps are inside a category, so other rules may also apply."
    }

    var createButtonTitle: String {
        switch destination {
        case .schedule: return "Add a schedule"
        case .dailyLimit: return "Add a daily limit"
        }
    }

    var createAccessibilityHint: String {
        switch destination {
        case .schedule: return "Opens a new schedule draft using a copy of these apps."
        case .dailyLimit: return "Opens a new daily limit draft using a copy of these apps."
        }
    }

    var retryAccessibilityLabel: String {
        "Reload saved \(destination.pluralLabel)"
    }

    var retryCompletionAnnouncement: String {
        switch state {
        case .unavailable:
            return "\(headingTitle). Still unavailable."
        case .matched, .availableToCreate, .informationalOnly:
            return "Saved \(destination.pluralLabel) updated."
        }
    }

    var body: some View {
        FlintCard(radius: 20, padding: EdgeInsets(top: 14, leading: 16, bottom: 14, trailing: 16)) {
            header

            if state == .matched {
                matchList
                    .padding(.top, 4)
            }

            Text(bodyCopy)
                .flintSecondary(13)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 2)

            if let categoryNote {
                Text(categoryNote)
                    .font(FlintFont.text(12, relativeTo: .caption))
                    .foregroundStyle(FlintBrand.stone)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 2)
            }

            if showsRetryButton {
                Button("Try again") {
                    retry()
                    retryTrigger += 1
                }
                    .buttonStyle(GhostButtonStyle(height: 44))
                    .accessibilityLabel(retryAccessibilityLabel)
                    .padding(.top, 8)
            } else if showsCreateButton {
                Button(createButtonTitle, action: create)
                    .buttonStyle(GhostButtonStyle(tint: FlintBrand.emberText, height: 44))
                    .accessibilityHint(createAccessibilityHint)
                    .padding(.top, 8)
            }
        }
        .task(id: retryTrigger) {
            guard retryTrigger > 0 else { return }
            await Task.yield()
            guard !Task.isCancelled else { return }
            UIAccessibility.post(notification: .announcement, argument: retryCompletionAnnouncement)
        }
    }

    @ViewBuilder
    private var header: some View {
        if state == .unavailable {
            if typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 6) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(FlintFont.text(15, weight: .semibold, relativeTo: .headline))
                        .accessibilityHidden(true)
                    Text(headingTitle)
                        .font(FlintFont.text(15, weight: .semibold, relativeTo: .headline))
                        .fixedSize(horizontal: false, vertical: true)
                }
                .foregroundStyle(isEnabled ? FlintBrand.emberText : FlintBrand.mist)
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isHeader)
            } else {
                Label(headingTitle, systemImage: "exclamationmark.triangle")
                    .font(FlintFont.text(15, weight: .semibold, relativeTo: .headline))
                    .foregroundStyle(isEnabled ? FlintBrand.emberText : FlintBrand.mist)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
            }
        } else {
            Text(headingTitle)
                .font(FlintFont.text(15, weight: .semibold, relativeTo: .headline))
                .foregroundStyle(isEnabled ? FlintBrand.bone : FlintBrand.mist)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
        }
    }

    private var matchList: some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
            : AnyLayout(FlintWrappingLayout(spacing: 6))
        return layout {
            matchItems
        }
        .opacity(isEnabled ? 1 : 0.6)
    }

    @ViewBuilder
    private var matchItems: some View {
        ForEach(Array(visibleMatches.enumerated()), id: \.offset) { _, name in
            FlintStatusPill(text: name, style: .quiet)
        }
        if overflowMatchCount > 0 {
            FlintStatusPill(text: "+\(overflowMatchCount) more", style: .quiet)
                .accessibilityLabel("\(overflowMatchCount) more matching \(destination.pluralLabel)")
        }
    }
}
