import Foundation
import FlintCore

/// Pure copy constants for the Instagram Hardcore preset so Emergency Pass
/// guidance stays aligned with the up-to-60-minute recovery contract.
enum InstagramPresetCopy {
    static let hardcoreSummary =
        "No ordinary breaks, early stop or changes to the app. The rule renews at 11:00 daily. Disable it for the next boundary, then delete the preset once all protection has ended. If you turned on App deletion protection (Hardcore & strict rules or any timed block), it also applies while this preset is active."

    static let emergencyPassSummary =
        "An available Emergency Pass pauses all protection for up to 60 minutes (you can resume sooner) and allows disabling rules. Usage can still count during recovery."

    static let emergencyPassButtonTitle = "Emergency Pass"
    static let emergencyPassButtonHint =
        "Review availability and recovery options. Opening this does not use a pass."
}

/// Typed snapshot of `FlintInstagram.Status` so view-state guards and unit tests
/// rely strictly on structured fields rather than parsing status message strings.
struct InstagramPresetSnapshot: Equatable, Sendable {
    let access: InstagramAccess
    let id: UUID?
    let queued: Date?
    let disabled: Bool
    let hasToken: Bool
    let message: String

    init(
        access: InstagramAccess,
        id: UUID? = nil,
        queued: Date? = nil,
        disabled: Bool = false,
        hasToken: Bool = false,
        message: String = ""
    ) {
        self.access = access
        self.id = id
        self.queued = queued
        self.disabled = disabled
        self.hasToken = hasToken
        self.message = message
    }

    @available(iOS 17.4, *)
    init(_ status: FlintInstagram.Status) {
        self.init(
            access: status.access,
            id: status.id,
            queued: status.queued,
            disabled: status.disabled,
            hasToken: status.token != nil,
            message: status.message
        )
    }

    func canEnable(hasSelectedApp: Bool) -> Bool {
        guard access.permitsSetup else { return false }
        if id == nil { return hasSelectedApp }
        return disabled && queued == nil && hasToken
    }
}

/// Confirmation payload that keeps expected preset identity (including a disabled
/// preset's UUID and flags) separate from the requested mutation operation.
struct InstagramPresetConfirmation: Identifiable, Equatable, Sendable {
    enum Operation: Equatable, Sendable {
        case enable
        case disable(id: UUID)

        var isEnabling: Bool {
            if case .enable = self { return true }
            return false
        }
    }

    struct ExpectedIdentity: Equatable, Sendable {
        let id: UUID?
        let disabled: Bool
        let queued: Date?

        init(id: UUID?, disabled: Bool, queued: Date? = nil) {
            self.id = id
            self.disabled = disabled
            self.queued = queued
        }

        init(_ snapshot: InstagramPresetSnapshot) {
            self.init(id: snapshot.id, disabled: snapshot.disabled, queued: snapshot.queued)
        }
    }

    let id: UUID
    let operation: Operation
    let expected: ExpectedIdentity
    let end: Date
    let selection: Data?

    init(
        id: UUID = UUID(),
        operation: Operation,
        expected: ExpectedIdentity,
        end: Date,
        selection: Data?
    ) {
        self.id = id
        self.operation = operation
        self.expected = expected
        self.end = end
        self.selection = selection
    }

    static func prepareEnable(
        prior: InstagramPresetSnapshot,
        latest: InstagramPresetSnapshot,
        boundary: Date?,
        encodedSelection: Data?
    ) -> InstagramPresetConfirmation? {
        guard latest.access.permitsSetup,
              latest.id == prior.id,
              latest.disabled == prior.disabled,
              latest.queued == nil,
              latest.id == nil || (latest.disabled && latest.hasToken),
              let boundary,
              let encodedSelection else {
            return nil
        }
        return InstagramPresetConfirmation(
            operation: .enable,
            expected: ExpectedIdentity(latest),
            end: boundary,
            selection: encodedSelection
        )
    }

    static func prepareDisable(
        owner: UUID,
        latest: InstagramPresetSnapshot,
        boundary: Date?
    ) -> InstagramPresetConfirmation? {
        guard latest.access.permitsSetup,
              latest.id == owner,
              !latest.disabled,
              latest.queued == nil,
              let boundary else {
            return nil
        }
        return InstagramPresetConfirmation(
            operation: .disable(id: owner),
            expected: ExpectedIdentity(latest),
            end: boundary,
            selection: nil
        )
    }

    /// Returns `true` only while live access and identity match the reviewed state.
    func matches(_ snapshot: InstagramPresetSnapshot) -> Bool {
        guard snapshot.access.permitsSetup,
              snapshot.id == expected.id,
              snapshot.disabled == expected.disabled,
              snapshot.queued == expected.queued,
              snapshot.queued == nil else {
            return false
        }
        switch operation {
        case .enable:
            return (snapshot.id == nil || (snapshot.disabled && snapshot.hasToken)) && selection != nil
        case let .disable(targetID):
            return snapshot.id == targetID && !snapshot.disabled
        }
    }

    /// Revalidates expected identity, access, and boundary right before invoking Core mutation.
    func canCommit(against snapshot: InstagramPresetSnapshot, currentBoundary: Date?) -> Bool {
        guard matches(snapshot), let currentBoundary else { return false }
        return currentBoundary == end
    }
}

/// Pure UI feedback state separating background polling, automatic refresh,
/// explicit manual "Check again", picker/review interruptions, and mutations.
struct InstagramPresetFeedbackState: Equatable, Sendable {
    enum Activity: Equatable, Sendable {
        case idle
        case autoRefreshing
        case manualChecking
        case mutating(MutationKind)
    }

    enum MutationKind: Equatable, Hashable, Sendable {
        case enable
        case disable
        case delete
    }

    enum InterruptionSource: Equatable, Hashable, Sendable {
        case picker
        case review
    }

    enum NoticePlacement: Equatable, Sendable {
        case selectionSection
        case hardcoreSection
    }

    enum Notice: Equatable, Hashable, Sendable {
        case invalidSelection
        case interrupted(InterruptionSource)
        case mutationFailed(MutationKind, checkedSinceFailure: Bool)
        case deleteRequiresDisable

        var placement: NoticePlacement {
            switch self {
            case .invalidSelection, .interrupted(.picker):
                return .selectionSection
            case .interrupted(.review), .mutationFailed, .deleteRequiresDisable:
                return .hardcoreSection
            }
        }

        var isError: Bool {
            switch self {
            case .invalidSelection, .mutationFailed, .deleteRequiresDisable:
                return true
            case .interrupted:
                return false
            }
        }

        var accessibilityIdentifier: String {
            switch self {
            case .invalidSelection:
                return "instagram.notice.selection"
            case .interrupted(.picker):
                return "instagram.notice.pickerInterrupted"
            case .interrupted(.review):
                return "instagram.notice.reviewInterrupted"
            case .mutationFailed:
                return "instagram.notice.unconfirmed"
            case .deleteRequiresDisable:
                return "instagram.notice.deleteRequiresDisable"
            }
        }

        var message: String {
            switch self {
            case .invalidSelection:
                return "Choose one app and remove all categories and websites."
            case .interrupted(.picker):
                return "App selection closed because Screen Time access or preset status changed. Nothing was saved."
            case .interrupted(.review):
                return "Confirmation was interrupted because Screen Time access or preset status changed. Nothing was saved."
            case .mutationFailed(.enable, checkedSinceFailure: false):
                return "Flint couldn’t confirm the preset was enabled. To refresh its status, tap Check again."
            case .mutationFailed(.enable, checkedSinceFailure: true):
                return "Your earlier enable change wasn’t confirmed. Review the current status above, then try again if needed."
            case .mutationFailed(.disable, checkedSinceFailure: false):
                return "Flint couldn’t confirm the preset will turn off. To refresh its status, tap Check again."
            case .mutationFailed(.disable, checkedSinceFailure: true):
                return "Your earlier disable change wasn’t confirmed. Review the current status above, then try again if needed."
            case .mutationFailed(.delete, checkedSinceFailure: false):
                return "Flint couldn’t confirm whether the preset was deleted."
            case .mutationFailed(.delete, checkedSinceFailure: true):
                return "Your earlier delete wasn’t confirmed. Review the current status above."
            case .deleteRequiresDisable:
                return "Turn off the Instagram preset first, then delete it once protection has ended."
            }
        }

        var shortUnconfirmedSuffix: String? {
            switch self {
            case .mutationFailed(.enable, _):
                return "Earlier enable change wasn’t confirmed."
            case .mutationFailed(.disable, _):
                return "Earlier disable change wasn’t confirmed."
            case .mutationFailed(.delete, _):
                return "Earlier delete wasn’t confirmed."
            default:
                return nil
            }
        }
    }

    enum CheckFeedback: Equatable, Sendable {
        case idle
        case checking
        case completed(access: InstagramAccess, at: Date)

        var isVisible: Bool {
            self != .idle
        }

        var isChecking: Bool {
            self == .checking
        }

        var isWarning: Bool {
            switch self {
            case .completed(access: .unavailable, _), .completed(access: .required, _):
                return true
            case .idle, .checking, .completed:
                return false
            }
        }

        var symbolName: String? {
            isWarning ? "exclamationmark.circle" : nil
        }

        var inlineText: String? {
            switch self {
            case .idle:
                return nil
            case .checking:
                return "Checking…"
            case let .completed(access, at):
                switch access {
                case .unavailable:
                    return "Checked · Unavailable"
                case .required:
                    return "Checked · Access needed"
                case .ready, .checking:
                    return "Checked · \(at.formatted(date: .omitted, time: .shortened))"
                }
            }
        }
    }

    struct StatusSyncEffect: Equatable, Sendable {
        let applied: Bool
        let shouldClosePicker: Bool
        let shouldCloseConfirmation: Bool
        let announcement: String?

        static let ignored = StatusSyncEffect(
            applied: false,
            shouldClosePicker: false,
            shouldCloseConfirmation: false,
            announcement: nil
        )
    }

    struct DeleteEffect: Equatable, Sendable {
        let opensDeletionGuard: Bool
        let announcement: String?
    }

    struct FeedbackDelivery: Equatable, Sendable {
        let focusNotice: Notice?
        let announcement: String?

        static let none = FeedbackDelivery(focusNotice: nil, announcement: nil)
    }

    enum ConfirmationCommitDecision: Equatable, Sendable {
        case proceed
        case interruptedByManualCheck(FeedbackDelivery)
        case ignore
    }

    private(set) var activity: Activity = .idle
    private(set) var checkFeedback: CheckFeedback = .idle
    private(set) var transientNotice: Notice?
    private(set) var unconfirmedMutationNotice: Notice?
    private(set) var refreshGeneration = 0
    private(set) var focusRequestGeneration = 0
    private var completedManualGeneration: Int?
    private var completedCheckOwner: UUID?
    private var suppressedPickerDismissal = false
    private var pendingModalNotice: Notice?
    private var pendingCoalescedAutoRefresh = false
    private var lastHandledConfirmationID: UUID?
    private var interruptedDuringManualGeneration: Int?

    var hasPendingModalFeedback: Bool {
        pendingModalNotice != nil
    }

    var hasPendingCoalescedAutoRefresh: Bool {
        pendingCoalescedAutoRefresh
    }

    var notice: Notice? {
        unconfirmedMutationNotice ?? transientNotice
    }

    var notices: [Notice] {
        [unconfirmedMutationNotice, transientNotice].compactMap { $0 }
    }

    func notices(in placement: NoticePlacement) -> [Notice] {
        notices.filter { $0.placement == placement }
    }

    var isMutating: Bool {
        if case .mutating = activity { return true }
        return false
    }

    var isCheckingManually: Bool {
        activity == .manualChecking
    }

    var isInteractionDisabled: Bool {
        isMutating || isCheckingManually
    }

    var isCheckDisabled: Bool { isInteractionDisabled }
    var canOpenEmergencyPass: Bool { !isMutating }
    var canStartAutoRefresh: Bool { !isInteractionDisabled }
    var canStartManualCheck: Bool { !isInteractionDisabled }
    var canStartMutation: Bool { !isInteractionDisabled }

    private static func permitsPickerSelection(for snapshot: InstagramPresetSnapshot) -> Bool {
        snapshot.access.permitsSetup && snapshot.id == nil
    }

    private mutating func clearCheckFeedback() {
        checkFeedback = .idle
        completedCheckOwner = nil
    }

    private mutating func invalidateCheckFeedbackIfObsolete(for latest: InstagramPresetSnapshot) {
        if case let .completed(checkedAccess, _) = checkFeedback,
           checkedAccess != latest.access || completedCheckOwner != latest.id {
            clearCheckFeedback()
        }
    }

    mutating func beginPicking() {
        suppressedPickerDismissal = false
        pendingModalNotice = nil
        focusRequestGeneration += 1
    }

    mutating func scheduleNoticeFocus(
        _ notice: Notice,
        deferUntilModalDismissed: Bool
    ) -> FeedbackDelivery {
        guard notices.contains(notice) else {
            pendingModalNotice = nil
            return .none
        }
        focusRequestGeneration += 1
        if deferUntilModalDismissed {
            pendingModalNotice = notice
            return .none
        }
        pendingModalNotice = nil
        return FeedbackDelivery(focusNotice: notice, announcement: nil)
    }

    mutating func consumePendingModalFeedback(modalPresented: Bool) -> FeedbackDelivery {
        guard !modalPresented, let notice = pendingModalNotice else { return .none }
        pendingModalNotice = nil
        guard notices.contains(notice) else { return .none }
        focusRequestGeneration += 1
        return FeedbackDelivery(focusNotice: notice, announcement: nil)
    }

    func canApplyFocus(for notice: Notice, generation: Int) -> Bool {
        generation == focusRequestGeneration && notices.contains(notice)
    }

    mutating func resolveDelivery(
        for effect: StatusSyncEffect,
        closingModal: Bool,
        modalPresented: Bool
    ) -> FeedbackDelivery {
        guard effect.applied else { return .none }
        if effect.shouldClosePicker || effect.shouldCloseConfirmation {
            let notice: Notice = effect.shouldClosePicker ? .interrupted(.picker) : .interrupted(.review)
            return scheduleNoticeFocus(
                notice,
                deferUntilModalDismissed: closingModal || modalPresented
            )
        }
        if modalPresented {
            return .none
        }
        guard let announcement = effect.announcement, !announcement.isEmpty else {
            return .none
        }
        return FeedbackDelivery(focusNotice: nil, announcement: announcement)
    }

    mutating func evaluateConfirmationCommit(
        confirmationID: UUID,
        modalClosing: Bool,
        modalPresented: Bool
    ) -> ConfirmationCommitDecision {
        guard lastHandledConfirmationID != confirmationID else {
            return .ignore
        }
        if isMutating {
            return .ignore
        }
        lastHandledConfirmationID = confirmationID
        if isCheckingManually {
            interruptedDuringManualGeneration = refreshGeneration
            transientNotice = .interrupted(.review)
            let delivery = scheduleNoticeFocus(
                .interrupted(.review),
                deferUntilModalDismissed: modalClosing || modalPresented
            )
            return .interruptedByManualCheck(delivery)
        }
        return .proceed
    }

    mutating func applyStatusUpdate(
        previous: InstagramPresetSnapshot,
        latest: InstagramPresetSnapshot,
        isPicking: Bool,
        confirmation: InstagramPresetConfirmation?
    ) -> StatusSyncEffect {
        invalidateCheckFeedbackIfObsolete(for: latest)

        if transientNotice == .invalidSelection, !Self.permitsPickerSelection(for: latest) {
            transientNotice = nil
        }

        if transientNotice == .deleteRequiresDisable,
           latest.disabled || latest.id == nil || latest.id != previous.id || !latest.access.permitsSetup {
            transientNotice = nil
        }

        let pickerInvalid = isPicking && (!latest.access.permitsSetup || latest.id != nil || latest.id != previous.id)
        let confirmationInvalid = confirmation.map { !$0.matches(latest) } ?? false

        if pickerInvalid {
            suppressedPickerDismissal = true
        }

        if pickerInvalid || confirmationInvalid {
            let source: InterruptionSource = pickerInvalid ? .picker : .review
            let interruption: Notice = .interrupted(source)
            transientNotice = interruption
            return StatusSyncEffect(
                applied: true,
                shouldClosePicker: pickerInvalid,
                shouldCloseConfirmation: confirmationInvalid,
                announcement: interruption.message
            )
        }

        return StatusSyncEffect(
            applied: true,
            shouldClosePicker: false,
            shouldCloseConfirmation: false,
            announcement: nil
        )
    }

    mutating func handlePickerDismissed(
        hasValidSelection: Bool,
        status: InstagramPresetSnapshot
    ) -> String? {
        if suppressedPickerDismissal {
            suppressedPickerDismissal = false
            return nil
        }
        guard Self.permitsPickerSelection(for: status) else {
            if transientNotice == .invalidSelection {
                transientNotice = nil
            }
            return nil
        }
        if !hasValidSelection {
            let invalid: Notice = .invalidSelection
            transientNotice = invalid
            return invalid.message
        }
        if transientNotice == .invalidSelection || transientNotice == .interrupted(.picker) {
            transientNotice = nil
        }
        return nil
    }

    mutating func recordReviewInterruption() -> String {
        let interruption: Notice = .interrupted(.review)
        transientNotice = interruption
        return interruption.message
    }

    mutating func beginAutoRefresh() -> Int? {
        guard canStartAutoRefresh else { return nil }
        refreshGeneration += 1
        activity = .autoRefreshing
        return refreshGeneration
    }

    mutating func requestCoalescedAutoRefresh() -> Int? {
        if let token = beginAutoRefresh() {
            pendingCoalescedAutoRefresh = false
            return token
        }
        if isCheckingManually {
            pendingCoalescedAutoRefresh = true
        }
        return nil
    }

    mutating func beginCoalescedAutoRefreshIfNeeded() -> Int? {
        guard pendingCoalescedAutoRefresh else { return nil }
        guard let token = beginAutoRefresh() else { return nil }
        pendingCoalescedAutoRefresh = false
        return token
    }

    mutating func finishAutoRefresh(
        token: Int,
        previous: InstagramPresetSnapshot,
        latest: InstagramPresetSnapshot,
        isPicking: Bool,
        confirmation: InstagramPresetConfirmation?
    ) -> StatusSyncEffect {
        guard token == refreshGeneration, activity == .autoRefreshing else {
            return .ignored
        }
        activity = .idle
        return applyStatusUpdate(
            previous: previous,
            latest: latest,
            isPicking: isPicking,
            confirmation: confirmation
        )
    }

    mutating func beginManualCheck() -> Int? {
        guard canStartManualCheck else { return nil }
        refreshGeneration += 1
        activity = .manualChecking
        checkFeedback = .checking
        completedCheckOwner = nil
        interruptedDuringManualGeneration = nil
        return refreshGeneration
    }

    mutating func finishManualCheck(
        token: Int,
        previous: InstagramPresetSnapshot,
        latest: InstagramPresetSnapshot,
        isPicking: Bool,
        confirmation: InstagramPresetConfirmation?,
        at now: Date,
        suppressAnnouncement: Bool = false
    ) -> StatusSyncEffect {
        guard token == refreshGeneration,
              activity == .manualChecking,
              completedManualGeneration != token else {
            return .ignored
        }
        completedManualGeneration = token
        activity = .idle
        checkFeedback = .completed(access: latest.access, at: now)
        completedCheckOwner = latest.id

        let interruptedDuringThisCheck = (interruptedDuringManualGeneration == token)
        if interruptedDuringThisCheck {
            interruptedDuringManualGeneration = nil
        }

        let sync = applyStatusUpdate(
            previous: previous,
            latest: latest,
            isPicking: isPicking,
            confirmation: confirmation
        )

        if case let .mutationFailed(kind, checkedSinceFailure: _) = unconfirmedMutationNotice {
            unconfirmedMutationNotice = .mutationFailed(kind, checkedSinceFailure: true)
        }

        let interrupted = sync.shouldClosePicker || sync.shouldCloseConfirmation
        if !interrupted && !interruptedDuringThisCheck {
            switch transientNotice {
            case .interrupted:
                transientNotice = nil
            case .deleteRequiresDisable:
                if latest.id == nil || latest.disabled {
                    transientNotice = nil
                }
            case .invalidSelection, .mutationFailed, nil:
                break
            }
        }

        return StatusSyncEffect(
            applied: true,
            shouldClosePicker: sync.shouldClosePicker,
            shouldCloseConfirmation: sync.shouldCloseConfirmation,
            announcement: suppressAnnouncement
                ? nil
                : Self.manualCompletionAnnouncement(
                    latest: latest,
                    transientNotice: transientNotice,
                    unconfirmedMutationNotice: unconfirmedMutationNotice,
                    interrupted: interrupted
                )
        )
    }

    mutating func beginMutation(_ kind: MutationKind) -> Int? {
        guard canStartMutation else { return nil }
        refreshGeneration += 1
        activity = .mutating(kind)
        pendingModalNotice = nil
        pendingCoalescedAutoRefresh = false
        focusRequestGeneration += 1
        return refreshGeneration
    }

    mutating func finishMutation(
        token: Int,
        kind: MutationKind,
        succeeded: Bool
    ) -> String? {
        guard token == refreshGeneration, activity == .mutating(kind) else { return nil }
        activity = .idle
        clearCheckFeedback()
        pendingModalNotice = nil
        focusRequestGeneration += 1
        transientNotice = nil
        if succeeded {
            unconfirmedMutationNotice = nil
            return nil
        }
        let failed: Notice = .mutationFailed(kind, checkedSinceFailure: false)
        unconfirmedMutationNotice = failed
        return failed.message
    }

    mutating func finishDelete(
        token: Int,
        outcome: FlintInstagramRemovalResult
    ) -> DeleteEffect {
        guard token == refreshGeneration, activity == .mutating(.delete) else {
            return DeleteEffect(opensDeletionGuard: false, announcement: nil)
        }
        activity = .idle
        pendingModalNotice = nil
        focusRequestGeneration += 1
        switch outcome {
        case .removed:
            transientNotice = nil
            unconfirmedMutationNotice = nil
            clearCheckFeedback()
            return DeleteEffect(opensDeletionGuard: false, announcement: nil)
        case .deletionBlocked:
            transientNotice = nil
            if case .mutationFailed(.delete, _) = unconfirmedMutationNotice {
                unconfirmedMutationNotice = nil
            }
            return DeleteEffect(opensDeletionGuard: true, announcement: nil)
        case .disabledOnly:
            switch unconfirmedMutationNotice {
            case .mutationFailed(.delete, _):
                unconfirmedMutationNotice = nil
            case .mutationFailed(.enable, checkedSinceFailure: false):
                unconfirmedMutationNotice = .mutationFailed(.enable, checkedSinceFailure: true)
            default:
                break
            }
            let req: Notice = .deleteRequiresDisable
            transientNotice = req
            return DeleteEffect(opensDeletionGuard: false, announcement: req.message)
        case .unavailable:
            clearCheckFeedback()
            transientNotice = nil
            let failed: Notice = .mutationFailed(.delete, checkedSinceFailure: false)
            unconfirmedMutationNotice = failed
            return DeleteEffect(opensDeletionGuard: false, announcement: failed.message)
        }
    }

    private static func manualCompletionAnnouncement(
        latest: InstagramPresetSnapshot,
        transientNotice: Notice?,
        unconfirmedMutationNotice: Notice?,
        interrupted: Bool
    ) -> String {
        var parts: [String] = []
        if latest.message.isEmpty {
            parts.append("Check complete.")
        } else {
            parts.append("Checked. \(latest.message)")
        }
        if interrupted, let message = transientNotice?.message {
            parts.append(message)
        }
        if let suffix = unconfirmedMutationNotice?.shortUnconfirmedSuffix {
            parts.append(suffix)
        }
        return parts.joined(separator: " ")
    }
}
