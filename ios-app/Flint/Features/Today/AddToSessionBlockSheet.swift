import SwiftUI
import UIKit
import FamilyControls
import FlintCore

/// Two-layer add-only tightening sheet for an active block-list focus session.
/// Layer 1 (UI): `FamilyActivityPicker` binds ONLY to a fresh empty `additions` draft
/// (`includeEntireCategory == false`), never to `vm.activeSelection` or the stored snapshot.
/// Layer 2 (Core): `FlintSessionController.tightenBlockList(expectedSessionID:additions:)`
/// performs a pure monotonic set union inside `withTransition` with readback and rollback.
struct AddToSessionBlockSheet: View {
    @ObservedObject var vm: SessionViewModel
    let expectedSessionID: String
    let onClose: () -> Void

    @State private var additions: FamilyActivitySelection
    @State private var showPicker = false
    @State private var inlineError: String?
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.scenePhase) private var scenePhase

    init(
        vm: SessionViewModel,
        expectedSessionID: String,
        onClose: @escaping () -> Void
    ) {
        self.vm = vm
        self.expectedSessionID = expectedSessionID
        self.onClose = onClose
        #if DEBUG
        if vm.active?.monitorName == "preview" {
            _additions = State(initialValue: SessionTightenPreviewFixture.initialDraftAdditions())
        } else {
            _additions = State(initialValue: FamilyActivitySelection(includeEntireCategory: false))
        }
        #else
        _additions = State(initialValue: FamilyActivitySelection(includeEntireCategory: false))
        #endif
    }

    private var frozen: FamilyActivitySelection {
        vm.activeSelection ?? FamilyActivitySelection(includeEntireCategory: false)
    }

    private var evaluation: FlintSessionTightenDraftEvaluation {
        FlintSessionTightenDraftEvaluation.evaluate(frozen: frozen, additions: additions)
    }

    private var isPomodoroRest: Bool {
        vm.pomodoroPhase?.isRest == true
    }

    private var primaryButtonTitle: String {
        isPomodoroRest ? "Add for next focus round" : "Add to active block"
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
                            Text("Anything you add stays blocked for the rest of this session. Already blocked items can't be removed. To add more time, use Extend session.")
                                .flintSecondary(14)
                                .lineSpacing(3)
                                .fixedSize(horizontal: false, vertical: true)
                                .padding(.horizontal, gutter)
                                .padding(.top, 12)

                            lockedCard
                                .padding(.horizontal, gutter)

                            chooseAdditionsCard(gutter: gutter)
                                .padding(.horizontal, gutter)

                            if typeSize.isAccessibilitySize {
                                footer
                                    .padding(.horizontal, gutter)
                                    .padding(.top, 6)
                            }
                        }
                        .padding(.bottom, 20)
                    }
                    .accessibilityIdentifier("tighten.scroll")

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
        .familyActivityPicker(isPresented: $showPicker, selection: $additions)
        .onAppear {
            if vm.active?.monitorName != "preview" {
                vm.refreshGroups()
            }
        }
        .onChange(of: scenePhase) { phase in
            if phase == .active, vm.active?.monitorName != "preview" {
                vm.refreshGroups()
            }
        }
        .onChange(of: additions) { _ in
            inlineError = nil
        }
    }

    private var headerRow: some View {
        let titleView = Text("Add more to block")
            .flintTitle(30)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(.isHeader)
            .accessibilityIdentifier("tighten.title")
        let closeButton = Button(action: onClose) {
            Image(systemName: "xmark").font(.system(size: 15, weight: .semibold))
        }
        .buttonStyle(CircleIconButtonStyle(size: 44, filled: true))
        .accessibilityLabel("Close")
        .accessibilityIdentifier("tighten.close")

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

    private var lockedCard: some View {
        let frozenCount = SessionViewModel.count(of: frozen)
        let summary = frozenCount > 0 ? SessionViewModel.summary(of: frozen) : "No items loaded"
        let headroomHints = FlintSessionTightenDraftEvaluation.headroomHints(for: frozen)

        return VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 10) {
                Text("CURRENTLY BLOCKED · LOCKED")
                    .flintEyebrow()
                    .fixedSize(horizontal: false, vertical: true)
                if frozenCount > 0 {
                    FlintAppIconStack(
                        targets: frozen.flintPickedTargets,
                        size: 32,
                        border: FlintBrand.card,
                        limit: 5,
                        resting: true,
                        totalCount: frozenCount
                    )
                }
                Text(summary)
                    .flintRowTitle()
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Currently blocked, locked. \(summary).")
            .accessibilityIdentifier("tighten.locked.card")

            if !headroomHints.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(headroomHints, id: \.self) { hint in
                        Text(hint)
                            .font(FlintFont.text(12, weight: .medium, relativeTo: .footnote))
                            .foregroundStyle(FlintBrand.emberText)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .accessibilityIdentifier("tighten.headroom")
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(FlintBrand.card))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(FlintBrand.border))
    }

    private func chooseAdditionsCard(gutter: CGFloat) -> some View {
        let eligibleGroups = vm.tightenEligibleSavedGroups
        return VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 8) {
                Button { showPicker = true } label: {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 10) {
                            Label("Choose apps & websites", systemImage: "plus.app")
                                .font(FlintFont.text(15, weight: .semibold, relativeTo: .headline))
                                .foregroundStyle(FlintBrand.bone)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 8)
                            FlintChevron()
                        }
                        VStack(alignment: .leading, spacing: 6) {
                            Label("Choose apps & websites", systemImage: "plus.app")
                                .font(FlintFont.text(15, weight: .semibold, relativeTo: .headline))
                                .foregroundStyle(FlintBrand.bone)
                                .fixedSize(horizontal: false, vertical: true)
                            Text("Opens Apple’s picker")
                                .flintSecondary(12)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(.vertical, 12)
                    .padding(.horizontal, 14)
                    .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(FlintBrand.bone(0.05)))
                    .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(FlintBrand.controlBorder))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("tighten.choose.button")
                .accessibilityHint("Opens Apple’s picker to choose extra apps, categories, or websites to add.")

                PickerFreezeTip()
                    .padding(.horizontal, 2)
            }

            if vm.groupsUnavailable {
                RuleReadFailureCard(list: .groups, retry: vm.refreshGroups)
                    .accessibilityIdentifier("tighten.groups.unavailable")
            } else if !eligibleGroups.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("SAVED GROUPS")
                        .flintEyebrow()
                        .fixedSize(horizontal: false, vertical: true)
                    savedGroupChips(eligibleGroups)
                }
            }

            if evaluation.addedCounts.total > 0 {
                VStack(alignment: .leading, spacing: 8) {
                    if !evaluation.newlyAdded.flintPickedTargets.isEmpty {
                        FlintAppIconStack(
                            targets: evaluation.newlyAdded.flintPickedTargets,
                            size: 30,
                            border: FlintBrand.card,
                            limit: 5,
                            resting: false,
                            totalCount: evaluation.addedCounts.total
                        )
                    }
                    Button("Clear draft") {
                        additions = FamilyActivitySelection(includeEntireCategory: false)
                        inlineError = nil
                    }
                    .buttonStyle(GhostButtonStyle(height: 44))
                    .accessibilityIdentifier("tighten.clear.button")
                }
            }

            Text(evaluation.statusMessage)
                .font(FlintFont.text(13, weight: evaluation.capOverflow.exceedsAny ? .semibold : .regular, relativeTo: .subheadline))
                .foregroundStyle(evaluation.capOverflow.exceedsAny ? FlintBrand.danger : FlintBrand.mist)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("tighten.status")

            if let inlineError {
                Text(inlineError)
                    .font(FlintFont.text(13, weight: .semibold, relativeTo: .subheadline))
                    .foregroundStyle(FlintBrand.danger)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("tighten.error")
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(FlintBrand.card))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(FlintBrand.border))
    }

    @ViewBuilder
    private func savedGroupChips(_ groups: [FlintAppGroup]) -> some View {
        let chips = ForEach(groups) { group in
            let name = FlintDisplayText.trimmedName(group.name, fallback: "Group")
            let staged = isGroupStaged(group)
            Button { stageSavedGroup(group) } label: {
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
                        .fixedSize(horizontal: !typeSize.isAccessibilitySize, vertical: true)
                    if staged {
                        Image(systemName: "checkmark")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(FlintBrand.emberText)
                            .accessibilityHidden(true)
                    }
                }
                .fixedSize(horizontal: !typeSize.isAccessibilitySize, vertical: true)
            }
            .buttonStyle(GroupChipButtonStyle(selected: staged))
            .accessibilityIdentifier("tighten.group.\(group.id)")
            .accessibilityLabel("\(name), \(FlintDisplayText.itemCount(group.itemCount))")
            .accessibilityAddTraits(staged ? .isSelected : [])
            .accessibilityHint("Adds this saved group's items to your draft additions without removing already blocked items.")
        }

        if typeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 8) { chips }
                .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) { chips }
                    .padding(.vertical, 4)
            }
            .accessibilityIdentifier("tighten.groups")
        }
    }

    private func isGroupStaged(_ group: FlintAppGroup) -> Bool {
        let sel = group.selection
        guard SessionViewModel.count(of: sel) > 0 else { return false }
        let combinedApps = frozen.applicationTokens.union(additions.applicationTokens)
        let combinedCats = frozen.categoryTokens.union(additions.categoryTokens)
        let combinedWebs = frozen.webDomainTokens.union(additions.webDomainTokens)
        return sel.applicationTokens.isSubset(of: combinedApps)
            && sel.categoryTokens.isSubset(of: combinedCats)
            && sel.webDomainTokens.isSubset(of: combinedWebs)
    }

    private func stageSavedGroup(_ group: FlintAppGroup) {
        inlineError = nil
        let validated: FamilyActivitySelection
        #if DEBUG
        if vm.active?.monitorName == "preview" {
            validated = group.selection
        } else {
            switch vm.validateTightenGroupAddition(group) {
            case let .success(selection):
                validated = selection
            case let .failure(problem):
                inlineError = problem.message
                UIAccessibility.post(notification: .announcement, argument: problem.message)
                return
            }
        }
        #else
        switch vm.validateTightenGroupAddition(group) {
        case let .success(selection):
            validated = selection
        case let .failure(problem):
            inlineError = problem.message
            UIAccessibility.post(notification: .announcement, argument: problem.message)
            return
        }
        #endif

        var next = FamilyActivitySelection(
            includeEntireCategory: additions.includeEntireCategory || validated.includeEntireCategory
        )
        next.applicationTokens = additions.applicationTokens.union(validated.applicationTokens)
        next.categoryTokens = additions.categoryTokens.union(validated.categoryTokens)
        next.webDomainTokens = additions.webDomainTokens.union(validated.webDomainTokens)
        additions = next
    }

    static func commitButtonAccessibilityHint(for evaluation: FlintSessionTightenDraftEvaluation) -> String {
        evaluation.canCommit ? "" : evaluation.statusMessage
    }

    private var footer: some View {
        VStack(spacing: 8) {
            Button(action: commitAdditions) {
                Text(primaryButtonTitle)
            }
            .buttonStyle(BoneButtonStyle())
            .disabled(!evaluation.canCommit)
            .accessibilityIdentifier("tighten.commit.button")
            .accessibilityHint(Self.commitButtonAccessibilityHint(for: evaluation))

            Button("Cancel", action: onClose)
                .buttonStyle(QuietButtonStyle())
                .accessibilityIdentifier("tighten.cancel.button")
        }
    }

    struct CommitResolution: Equatable {
        var shouldDismiss: Bool
        var inlineError: String?
        var announcement: String?
    }

    static func resolveCommit(
        outcome: FlintSessionTightenOutcome,
        activeAfterCommit: Bool
    ) -> CommitResolution {
        switch outcome {
        case .applied, .appliedDeferredToFocus:
            return .init(
                shouldDismiss: true,
                inlineError: nil,
                announcement: SessionViewModel.tightenConfirmationText(for: outcome)
            )
        case .sessionEnded, .sessionChanged, .noActiveSession:
            return .init(shouldDismiss: true, inlineError: nil, announcement: nil)
        case .noNewTargets:
            let message = "Everything you chose is already blocked in this session."
            return .init(shouldDismiss: false, inlineError: message, announcement: message)
        case let .tokenCapExceeded(overflow):
            return .init(shouldDismiss: false, inlineError: overflow.message, announcement: overflow.message)
        case .ordinaryBreakActive:
            let message = "Resume your session before adding more to block."
            return .init(shouldDismiss: false, inlineError: message, announcement: message)
        case .notAuthorized:
            let message = "Restore Screen Time access before adding more to block."
            return .init(shouldDismiss: false, inlineError: message, announcement: message)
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
        case .notAllowedForAllowList:
            let message = "Adding more to block isn't available during an Allow List session."
            return .init(shouldDismiss: false, inlineError: message, announcement: message)
        case .transitionBusy:
            let message = "Flint is busy finishing another protection update. Try again in a moment."
            return .init(shouldDismiss: false, inlineError: message, announcement: message)
        case .unavailable:
            let message = "Couldn't update this session right now. Already blocked items stayed unchanged — try again."
            return .init(shouldDismiss: false, inlineError: message, announcement: message)
        }
    }

    private func commitAdditions() {
        inlineError = nil
        let outcome = vm.tightenActiveBlockList(expectedSessionID: expectedSessionID, additions: additions)
        let resolution = Self.resolveCommit(outcome: outcome, activeAfterCommit: vm.active != nil)
        inlineError = resolution.inlineError
        if let announcement = resolution.announcement {
            UIAccessibility.post(notification: .announcement, argument: announcement)
        }
        if resolution.shouldDismiss {
            onClose()
        }
    }
}
