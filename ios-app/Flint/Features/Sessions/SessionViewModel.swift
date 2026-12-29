import Foundation
import FamilyControls
import FlintCore
import Combine
import UIKit

/// Drives the Today tab: holds the picker selection, duration, break level, and the live
/// countdown for an active session — and the "complete" moment when one runs to its end.
@MainActor
final class SessionViewModel: ObservableObject {
    /// A session that ran to its end, shown once on the Complete screen.
    struct Finished: Equatable {
        let id: String
        let name: String
        let focusedSeconds: TimeInterval
        let todaySeconds: TimeInterval?
        let isPreview: Bool
        let historyDegraded: Bool
        /// "4 of 4 rounds" for a Pomodoro chain, from observed planned rests (F01).
        var roundsText: String? = nil
        // Compatibility for RootView's existing presentation identity.
        var minutes: Int { Int(max(0, focusedSeconds) / 60) }
    }

    @Published var selection = FamilyActivitySelection()
    /// The Start sheet's mode for the *next* immediate session. Shortcuts and the Focus filter
    /// stay block-list only (they use Today's default selection), so this is UI state only.
    @Published var allowListMode = false
    /// The apps an Allow List session keeps available. Kept apart from `selection` so an allow
    /// list never becomes Today's block-list default (ADR-012 §7).
    @Published var allowListSelection = FamilyActivitySelection()
    @Published var durationMinutes: Int = 45
    @Published var breakLevel: BreakLevel = .harder
    /// Pomodoro mode: the whole focus/rest chain is one commitment (F01).
    @Published var isPomodoro = false
    @Published var pomodoroFocusMinutes = FlintPomodoroConfig.standard.focusMinutes
    @Published var pomodoroRestMinutes = FlintPomodoroConfig.standard.breakMinutes
    @Published var pomodoroRounds = FlintPomodoroConfig.standard.rounds
    @Published var pomodoroLongRestMinutes: Int?
    @Published var pomodoroLongRestEvery: Int?
    /// Cached Removal Guard deferred-off status for the active session, refreshed on lifecycle
    /// events so 1 Hz `tick()` / `SessionView.body` re-renders never perform App Group lock/disk I/O.
    struct RemovalGuardOffPendingState: Equatable {
        let pending: Bool
        let until: Date?
        static let none = RemovalGuardOffPendingState(pending: false, until: nil)
    }

    @Published private(set) var active: FlintActiveSession? {
        didSet {
            if active?.id != oldValue?.id {
                tightenConfirmationMessage = nil
                extendConfirmationMessage = nil
            }
            if active?.monitorName != "preview" {
                activeSelection = active.flatMap { loadActiveSelection($0.id) }
            }
            refreshRemovalGuardOffPending()
        }
    }
    /// The running session's own frozen targets — published so tightening re-renders
    /// `FlintAppIconStack` immediately even though `FlintActiveSession` is immutable (INV-3).
    @Published private(set) var activeSelection: FamilyActivitySelection?
    @Published private(set) var activeRemovalGuardOffPending: RemovalGuardOffPendingState = .none
    @Published var tightenConfirmationMessage: String?
    @Published var extendConfirmationMessage: String?
    @Published private(set) var remaining: TimeInterval = 0
    /// The running chain's phase and its remaining time, derived from trusted logical time.
    @Published private(set) var pomodoroPhase: FlintPomodoroPlan.Phase?
    @Published private(set) var phaseRemaining: TimeInterval = 0
    @Published private(set) var savedGroups: [FlintAppGroup] = []
    @Published private(set) var groupsUnavailable = false
    @Published var groupFeedback: String?
    @Published var blockedGroupDeletion: RuleDeletionGuardPresentation?
    private let loadGroups: () -> [FlintAppGroup]?
    private let saveGroup: (FlintAppGroup) -> Result<[FlintAppGroup], FlintAppGroupMutationError>
    private let deleteGroupByID: (String) -> Result<[FlintAppGroup], FlintAppGroupMutationError>
    private let persistBlockSelection: (FamilyActivitySelection) -> Void
    private let loadActiveSelection: (String) -> FamilyActivitySelection?
    private let tightenBlockListAction: (String, FamilyActivitySelection) -> FlintSessionTightenOutcome
    private let extendSessionAction: (String, Int) -> FlintSessionExtendOutcome
    private let readRemovalGuardOffPending: (FlintActiveSession) -> (pending: Bool, until: Date?)
    private let loadSleepAllowGroupID: () -> String?
    @Published var finished: Finished? {
        didSet {
            if finished == nil, let oldValue {
                UserDefaults.standard.set(oldValue.id, forKey: FocusHistoryModel.shared.acknowledgementKey)
            }
        }
    }
    @Published var errorText: String?
    @Published private(set) var needsProtectionResume = false
    /// A Harder early stop in progress: the persisted wait (ADR-012 §4) and its end.
    @Published private(set) var harderStop: HarderStop?
    @Published private(set) var breakWait: HarderStop?
    @Published private(set) var ordinaryBreak: FlintOrdinaryGrantState.Record?
    @Published private(set) var breakRemaining: TimeInterval = 0
    @Published private(set) var breakPreview = FlintOrdinaryBreakPreview.unavailable
    @Published private(set) var breakNotice: String?
    @Published private(set) var resumingBreak = false
    @Published var confirmingBreak = false
    private var breakRequest: FlintBreakAuthorization.Request?
    private let readBreakStatus: () -> FlintOrdinaryBreakStatus
    private let readBreakPreview: () -> FlintOrdinaryBreakPreview
    private let readNoticeAcknowledgement: () -> String?
    private let saveNoticeAcknowledgement: (String) -> Void
    private let resumeOrdinaryBreak: (String) -> FlintOrdinaryBreakResumeOutcome
    private let reconcileOrdinaryBreak: () async -> Void
    private var breakNoticeID: String?
    private var breakReconcilePending = false
    private let observesLifecycle: Bool

    var activeRequiresTypingChallenge: Bool {
        active?.requiresTypingChallenge == true
    }

    static func harderStopPreview(waitMinutes: Int, requiresTypingChallenge: Bool) -> String {
        let unit = waitMinutes == 1 ? "minute" : "minutes"
        if requiresTypingChallenge {
            return "Wait \(waitMinutes) \(unit), then type a short phrase to end early."
        }
        return "Wait \(waitMinutes) \(unit), then confirm End early."
    }

    var stopPreview: String {
        guard let active else { return "Not running" }
        switch active.breakLevel {
        case .easy: return "Tap End early to end this session now."
        case .hardcore: return "No early end; wait until it ends or use an available Emergency Pass."
        case .harder:
            guard case let .success(state)? = FlintProtectionLedger.appGroup()?.peek() else { return "Protection state unavailable" }
            let wait = FlintProtectionPolicy.harderWait(forCount: state.harder[active.id]?.committedCount ?? 0)
            return Self.harderStopPreview(
                waitMinutes: Int(wait / 60),
                requiresTypingChallenge: active.requiresTypingChallenge
            )
        }
    }

    enum HarderStop: Equatable {
        /// The wait is running until `until`; `total` drives the ring.
        case waiting(until: Date, total: TimeInterval)
        /// The wait has passed; a final explicit confirmation ends the session.
        case ready(total: TimeInterval)
    }

    private let controller = FlintSessionController()
    private let readActiveSession: () -> FlintActiveSession?
    private let notificationCenter: NotificationCenter
    private var timer: Timer?
    /// The saved group last applied, so a start from an unchanged preset is reported as one.
    private var appliedGroupSelection: FamilyActivitySelection?
    private var completionForeground: AnyCancellable?
    private var reconciled: AnyCancellable?
    private var configurationChanged: AnyCancellable?

    init(initialSession: FlintActiveSession? = nil, observeLifecycle: Bool = true,
         observeConfigurationChanges: Bool? = nil,
         notificationCenter: NotificationCenter = .default,
         breakStatus: @escaping () -> FlintOrdinaryBreakStatus = FlintOrdinaryBreaks.status,
         breakPreview: @escaping () -> FlintOrdinaryBreakPreview = FlintOrdinaryBreaks.previewForCurrentSession,
         readNoticeAcknowledgement: @escaping () -> String? = { UserDefaults.standard.string(forKey: "flint.ordinaryBreak.acknowledgedNotice") },
         saveNoticeAcknowledgement: @escaping (String) -> Void = { UserDefaults.standard.set($0, forKey: "flint.ordinaryBreak.acknowledgedNotice") },
         resumeOrdinaryBreak: @escaping (String) -> FlintOrdinaryBreakResumeOutcome = FlintOrdinaryBreaks.resumeNowOutcome,
         reconcileOrdinaryBreak: @escaping () async -> Void = {
             _ = await Task.detached(priority: .utility) { FlintOrdinaryBreaks.reconcile() }.value
         },
         loadGroups: (() -> [FlintAppGroup]?)? = nil,
         saveGroup: ((FlintAppGroup) -> Result<[FlintAppGroup], FlintAppGroupMutationError>)? = nil,
         deleteGroup: ((String) -> Result<[FlintAppGroup], FlintAppGroupMutationError>)? = nil,
         persistBlockSelection: ((FamilyActivitySelection) -> Void)? = nil,
         loadActiveSelection: ((String) -> FamilyActivitySelection?)? = nil,
         tightenBlockList: ((String, FamilyActivitySelection) -> FlintSessionTightenOutcome)? = nil,
         extendSession: ((String, Int) -> FlintSessionExtendOutcome)? = nil,
         readRemovalGuardOffPending: ((FlintActiveSession) -> (pending: Bool, until: Date?))? = nil,
         loadSleepAllowGroupID: (() -> String?)? = nil,
         readActiveSession: (() -> FlintActiveSession?)? = nil) {
        self.notificationCenter = notificationCenter
        readBreakStatus = breakStatus; readBreakPreview = breakPreview; observesLifecycle = observeLifecycle
        self.readNoticeAcknowledgement = readNoticeAcknowledgement; self.saveNoticeAcknowledgement = saveNoticeAcknowledgement
        self.resumeOrdinaryBreak = resumeOrdinaryBreak
        self.reconcileOrdinaryBreak = reconcileOrdinaryBreak
        let groupsController = FlintAppGroupsController()
        self.loadGroups = loadGroups ?? { groupsController.loadGroupsIfAvailable() }
        self.saveGroup = saveGroup ?? { groupsController.saveGroup($0) }
        self.deleteGroupByID = deleteGroup ?? { groupsController.deleteGroup(id: $0) }
        self.persistBlockSelection = persistBlockSelection ?? { FlintGroupStore()?.saveSelection($0) }
        let selectionLoader = loadActiveSelection ?? { FlintGroupStore()?.loadSessionSelection(sessionID: $0) }
        self.loadActiveSelection = selectionLoader
        let sessionController = self.controller
        self.readActiveSession = readActiveSession ?? { sessionController.activeSession }
        self.tightenBlockListAction = tightenBlockList ?? { expectedSessionID, additions in
            sessionController.tightenBlockList(expectedSessionID: expectedSessionID, additions: additions)
        }
        self.extendSessionAction = extendSession ?? { expectedSessionID, additionalMinutes in
            sessionController.extendActiveSession(expectedSessionID: expectedSessionID, additionalMinutes: additionalMinutes)
        }
        #if DEBUG
        let previewConfig = observeLifecycle ? SessionTightenPreviewFixture.loadConfiguration() : nil
        self.readRemovalGuardOffPending = readRemovalGuardOffPending ?? { session in
            if session.monitorName == "preview" {
                if previewConfig?.removalGuardOffPending == true
                    || ProcessInfo.processInfo.arguments.contains("-FlintUIPreviewRemovalGuardOffPending") {
                    return (true, session.endsAt)
                }
                return (false, nil)
            }
            return Self.defaultRemovalGuardOffPending(for: session, clock: .system)
        }
        self.loadSleepAllowGroupID = loadSleepAllowGroupID ?? {
            if let previewConfig { return previewConfig.sleepAllowGroupID }
            return FlintSleepConfig.load()?.allowGroupID
        }
        #else
        self.readRemovalGuardOffPending = readRemovalGuardOffPending ?? { session in
            Self.defaultRemovalGuardOffPending(for: session, clock: .system)
        }
        self.loadSleepAllowGroupID = loadSleepAllowGroupID ?? { FlintSleepConfig.load()?.allowGroupID }
        #endif
        if !observeLifecycle {
            active = initialSession
            activeSelection = initialSession.flatMap { selectionLoader($0.id) }
            remaining = initialSession?.logicalRemaining(clock: sessionClock) ?? 0
            if observeConfigurationChanges == true {
                subscribeToConfigurationChanges()
            }
            return
        }
        if let saved = FlintGroupStore()?.loadSelection() { selection = saved }
        refreshGroups()
        let savedPomodoro = FlintPomodoroConfig.load()
        pomodoroFocusMinutes = savedPomodoro.focusMinutes
        pomodoroRestMinutes = savedPomodoro.breakMinutes
        pomodoroRounds = savedPomodoro.rounds
        pomodoroLongRestMinutes = savedPomodoro.longRestMinutes
        pomodoroLongRestEvery = savedPomodoro.longRestEvery
        active = initialSession ?? self.readActiveSession()
        activeSelection = active.flatMap { selectionLoader($0.id) }
        #if DEBUG
        // `-FlintUIPreviewSession <easy|harder|hardcore>` shows a running session in the Simulator,
        // which can't grant Screen Time. Nothing is shielded; the UI only.
        let args = ProcessInfo.processInfo.arguments
        // UI-only failure fixture; does not start or authorize a session.
        if let i = args.firstIndex(of: "-FlintUIPreviewSessionError"), args.indices.contains(i + 1) {
            errorText = args[i + 1]
        }
        if let previewConfig {
            if let clockOverride = previewConfig.clockOverride {
                sessionClock = clockOverride
            }
            active = previewConfig.session
            activeSelection = previewConfig.activeSelection
            pomodoroPhase = previewConfig.pomodoroPhase
            phaseRemaining = previewConfig.phaseRemaining
            ordinaryBreak = previewConfig.ordinaryBreak
            breakRemaining = previewConfig.ordinaryBreak != nil ? 240 : 0
            if let previewGroups = previewConfig.groups {
                savedGroups = previewGroups
                groupsUnavailable = false
            } else {
                savedGroups = []
                groupsUnavailable = true
            }
        }
        #endif
        refreshRemovalGuardOffPending()
        startTicking()
        refreshCompletion()
        completionForeground = NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)
            .sink { [weak self] _ in Task { @MainActor in self?.syncActive(); self?.refreshCompletion() } }
        // A session ended elsewhere — the locked gate's Emergency Pass, a Shortcut, the monitor —
        // must not linger on screen as a phantom countdown.
        reconciled = notificationCenter.publisher(for: .flintProtectionReconciled)
            .sink { [weak self] _ in Task { @MainActor in self?.syncActive() } }
        if observeConfigurationChanges ?? true {
            subscribeToConfigurationChanges()
        }
    }

    private func subscribeToConfigurationChanges() {
        configurationChanged = notificationCenter.publisher(for: .flintProtectionConfigurationChanged)
            .sink { [weak self] notification in
                guard let self else { return }
                let isSelf = (notification.object as AnyObject?) === self
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.refreshRemovalGuardOffPending()
                    if !isSelf {
                        self.refreshBreakStatus()
                    }
                }
            }
    }

    private func syncActive() {
        updateActive(readActiveSession())
    }

    /// Foreground/notification refresh must observe grant and selection changes even for the same session.
    func updateActive(_ current: FlintActiveSession?) {
        guard active?.monitorName != "preview" else { return }
        refreshBreakStatus()
        if current == active {
            refreshActiveSelection()
            refreshRemovalGuardOffPending()
            return
        }
        active = current
        if current == nil {
            remaining = 0
            pomodoroPhase = nil
            phaseRemaining = 0
            harderStop = nil
            activeSelection = nil
            clearLocalBreakCooldown()
            timer?.invalidate()
            if observesLifecycle { refreshCompletion() }
        } else {
            startTicking()
        }
    }

    func refreshActiveSelection() {
        guard active?.monitorName != "preview" else { return }
        activeSelection = active.flatMap { loadActiveSelection($0.id) }
    }

    /// The running chain's phase line: "Focus · round 2 of 4 · 12:03 left" or
    /// "Rest · focus resumes in 4:10". nil for an ordinary session.
    var phaseLine: String? {
        guard let phase = pomodoroPhase, let plan = active?.pomodoro else { return nil }
        let clock = Self.clockText(phaseRemaining)
        return phase.isRest
            ? "Rest · focus resumes in \(clock)"
            : "Focus · round \(phase.round) of \(plan.rounds) · \(clock) left"
    }

    static func clockText(_ value: TimeInterval) -> String {
        let total = max(0, Int(value.rounded()))
        let hours = total / 3600, minutes = (total % 3600) / 60, seconds = total % 60
        return hours > 0 ? String(format: "%d:%02d:%02d", hours, minutes, seconds)
                         : String(format: "%02d:%02d", minutes, seconds)
    }

    // MARK: Saved app groups (presets)

    func refreshGroups() {
        if let loaded = loadGroups() {
            if groupsUnavailable { groupFeedback = nil }
            savedGroups = loaded
            groupsUnavailable = false
        } else {
            savedGroups = []
            groupsUnavailable = true
        }
    }

    /// Only the individually picked apps from the Allow List draft. Categories and websites are
    /// never allowed, counted, shown, or saved as kept apps.
    var allowListAppsSelection: FamilyActivitySelection {
        var apps = FamilyActivitySelection()
        apps.applicationTokens = allowListSelection.applicationTokens
        return apps
    }

    /// True when Apple's Allow List picker holds category or website picks that Flint ignores.
    var allowListHasIgnoredSelections: Bool {
        !allowListSelection.categoryTokens.isEmpty || !allowListSelection.webDomainTokens.isEmpty
    }

    /// Explicit mode-specific copy for the Save-as-group confirmation dialog.
    var saveGroupPromptMessage: String {
        guard allowListMode else {
            return "Saves this Block List selection so you can reuse it later."
        }
        let count = allowListAppsSelection.applicationTokens.count
        let countText = FlintDisplayText.appCount(count)
        if allowListHasIgnoredSelections {
            return "Saves only the \(countText) kept open. Category and website picks aren’t saved, and your Block List stays unchanged."
        }
        let demonstrative = count == 1 ? "this" : "these"
        return "Saves only \(demonstrative) \(countText) kept open as a reusable group. Your Block List stays unchanged."
    }

    /// Applies an apps-only copy into the Allow List draft without touching the Block List,
    /// saving a group, or starting a session.
    @discardableResult
    func applyAllowListGroupSelection(_ candidate: FamilyActivitySelection) -> RuleGroupDraft.Problem? {
        guard allowListMode else {
            groupFeedback = RuleGroupDraft.Problem.draftChanged.message
            return .draftChanged
        }
        guard candidate.categoryTokens.isEmpty && candidate.webDomainTokens.isEmpty else {
            groupFeedback = RuleGroupDraft.Problem.allowAppsOnly.message
            return .allowAppsOnly
        }
        if let issue = FlintSelectionValidation.issue(for: candidate, context: .allowList) {
            let problem = RuleGroupDraft.Problem.invalid(issue, .allowList)
            groupFeedback = problem.message
            return problem
        }
        allowListSelection = candidate
        groupFeedback = nil
        errorText = nil
        return nil
    }

    @discardableResult
    func saveSelectionAsGroup(name: String) -> Bool {
        let context: FlintSelectionContext = allowListMode ? .allowList : .blockList
        let candidate = startSelection
        if let issue = FlintSelectionValidation.issue(for: candidate, context: context) {
            groupFeedback = issue.message(for: context)
            return false
        }
        let resolvedName = FlintDisplayText.trimmedName(name, fallback: "Group")
        let group = FlintAppGroup(name: resolvedName, selection: candidate)
        switch saveGroup(group) {
        case let .success(updated):
            savedGroups = updated
            groupsUnavailable = false
            groupFeedback = nil
            return true
        case .failure(.staleState):
            refreshGroups()
            groupFeedback = "Saved groups changed. Try saving again."
            return false
        case .failure(.unavailable), .failure(.protectedGroup), .failure(.deletionBlocked):
            refreshGroups()
            groupFeedback = allowListMode
                ? "Couldn’t save kept apps as a group right now. Try again."
                : "Couldn’t save app group right now. Try again."
            return false
        }
    }

    @discardableResult
    func applyGroup(_ group: FlintAppGroup) -> Result<FamilyActivitySelection, RuleGroupDraft.Problem> {
        var reloaded: [FlintAppGroup]?
        var didReload = false
        let draft = RuleGroupDraft(original: selection, context: .blockList)
        let outcome = draft.copy(
            group,
            current: selection,
            mode: allowListMode ? .allowList : .blockList,
            editable: true,
            reloading: {
                didReload = true
                let latest = self.loadGroups()
                reloaded = latest
                return latest
            }
        )
        if didReload {
            if let reloaded {
                savedGroups = reloaded
                groupsUnavailable = false
            } else {
                savedGroups = []
                groupsUnavailable = true
            }
        }
        switch outcome {
        case let .success(verified):
            selection = verified
            appliedGroupSelection = verified
            groupFeedback = nil
            errorText = nil
            persistSelection()
        case let .failure(problem):
            groupFeedback = problem.message
        }
        return outcome
    }

    func deleteGroup(_ group: FlintAppGroup) {
        let displayName = FlintDisplayText.trimmedName(group.name, fallback: "Group")
        switch deleteGroupByID(group.id) {
        case let .success(updated):
            savedGroups = updated
            groupsUnavailable = false
            if appliedGroupSelection == group.selection { appliedGroupSelection = nil }
            groupFeedback = nil
            blockedGroupDeletion = nil
        case let .failure(.deletionBlocked(blockers, nextOpportunity, hasOpenEnded)):
            groupFeedback = nil
            blockedGroupDeletion = RuleDeletionGuardPresentation(
                itemName: displayName,
                itemType: "group",
                stableID: group.id,
                status: .blocked(from: blockers, nextOpportunity: nextOpportunity, hasOpenEnded: hasOpenEnded)
            )
        case let .failure(.protectedGroup(reason)):
            groupFeedback = "Can’t delete \(displayName): \(reason)"
        case .failure(.staleState):
            refreshGroups()
            groupFeedback = "Saved groups changed. Check the list and try again."
        case .failure(.unavailable):
            refreshGroups()
            blockedGroupDeletion = RuleDeletionGuardPresentation(
                itemName: displayName,
                itemType: "group",
                stableID: group.id,
                status: .unavailable
            )
        }
    }

    func recheckBlockedGroupDeletion() {
        guard let current = blockedGroupDeletion else { return }
        Task {
            let evaluated = await Task.detached(priority: .userInitiated) {
                FlintRuleDeletionGuard.evaluate()
            }.value
            switch evaluated {
            case .allowed:
                blockedGroupDeletion = nil
            case .unavailable:
                blockedGroupDeletion = RuleDeletionGuardPresentation(
                    itemName: current.itemName,
                    itemType: current.itemType,
                    stableID: current.stableID,
                    status: .unavailable
                )
            case let .blocked(blockers, nextOpportunity, hasOpenEnded):
                blockedGroupDeletion = RuleDeletionGuardPresentation(
                    itemName: current.itemName,
                    itemType: current.itemType,
                    stableID: current.stableID,
                    status: .blocked(from: blockers, nextOpportunity: nextOpportunity, hasOpenEnded: hasOpenEnded)
                )
            }
        }
    }

    var selectionCount: Int { Self.count(of: selection) }

    /// "7 apps · 2 sites" — what the selection blocks, in the design's words.
    var selectionSummary: String { Self.summary(of: selection) }

    /// The targets the next start uses: the allow list's kept apps, or the block list. An allow
    /// list's exceptions are individually picked apps only (as the controller enforces), so its
    /// category and website picks are never counted, shown or sent as kept apps.
    var startSelection: FamilyActivitySelection {
        allowListMode ? allowListAppsSelection : selection
    }

    /// What would stop the next start, using the same validation the controller enforces. An
    /// allow list with no app is refused (it would shield everything Screen Time can shield).
    var startSelectionIssue: FlintSelectionIssue? {
        FlintSelectionValidation.issue(for: startSelection, context: allowListMode ? .allowList : .blockList)
    }

    var startSelectionCount: Int { Self.count(of: startSelection) }

    /// Saved groups eligible as block-list additions during an active session: excludes
    /// `FlintSleepConfig.load()?.allowGroupID` so keep-open "Essentials" groups are never
    /// offered as one-tap block additions (AT-S09).
    var tightenEligibleSavedGroups: [FlintAppGroup] {
        let excludedSleepGroupID = loadSleepAllowGroupID()
        return savedGroups.filter { group in
            if let excludedSleepGroupID, group.id == excludedSleepGroupID { return false }
            return true
        }
    }

    /// Reloads saved groups fresh and validates that `group` is unchanged, not bound as Sleep's
    /// allow-list group, and valid as a block-list selection before staging its tokens as additions.
    func validateTightenGroupAddition(_ group: FlintAppGroup) -> Result<FamilyActivitySelection, RuleGroupDraft.Problem> {
        guard let latest = loadGroups() else {
            savedGroups = []
            groupsUnavailable = true
            return .failure(.unavailable)
        }
        savedGroups = latest
        groupsUnavailable = false
        if let excludedSleepGroupID = loadSleepAllowGroupID(), group.id == excludedSleepGroupID {
            return .failure(.changed)
        }
        guard !group.id.isEmpty, latest.filter({ $0.id == group.id }) == [group] else {
            return .failure(.changed)
        }
        if let issue = FlintSelectionValidation.issue(for: group.selection, context: .blockList) {
            return .failure(.invalid(issue, .blockList))
        }
        return .success(group.selection)
    }

    /// Commits add-only tightening through Core, updating `@Published activeSelection`, posting
    /// `.flintProtectionConfigurationChanged`, refreshing break status, and deriving confirmation
    /// copy strictly from Core's returned outcome (`.applied` vs `.appliedDeferredToFocus`).
    @discardableResult
    func tightenActiveBlockList(
        expectedSessionID: String,
        additions: FamilyActivitySelection
    ) -> FlintSessionTightenOutcome {
        #if DEBUG
        if let previewSession = active, previewSession.monitorName == "preview" {
            guard previewSession.id == expectedSessionID else { return .sessionChanged }
            guard !previewSession.isAllowList else { return .notAllowedForAllowList }
            guard ordinaryBreak == nil else { return .ordinaryBreakActive }
            guard let frozen = activeSelection else { return .unavailable }
            let evaluation = FlintSessionTightenDraftEvaluation.evaluate(frozen: frozen, additions: additions)
            guard evaluation.addedCounts.total > 0 else { return .noNewTargets }
            if evaluation.capOverflow.exceedsAny { return .tokenCapExceeded(evaluation.capOverflow) }
            let outcome: FlintSessionTightenOutcome = pomodoroPhase?.isRest == true
                ? .appliedDeferredToFocus(merged: evaluation.merged, added: evaluation.newlyAdded, addedCounts: evaluation.addedCounts)
                : .applied(merged: evaluation.merged, added: evaluation.newlyAdded, addedCounts: evaluation.addedCounts)
            activeSelection = evaluation.merged
            tightenConfirmationMessage = Self.tightenConfirmationText(for: outcome)
            NotificationCenter.default.post(name: .flintProtectionConfigurationChanged, object: nil)
            return outcome
        }
        #endif

        let outcome = tightenBlockListAction(expectedSessionID, additions)
        switch outcome {
        case let .applied(merged, _, _), let .appliedDeferredToFocus(merged, _, _):
            activeSelection = merged
            tightenConfirmationMessage = Self.tightenConfirmationText(for: outcome)
            errorText = nil
            NotificationCenter.default.post(name: .flintProtectionConfigurationChanged, object: nil)
            refreshBreakStatus()
        case .sessionEnded:
            if observesLifecycle {
                controller.finishIfExpired()
                syncActive()
                refreshCompletion()
            } else {
                refreshActiveSelection()
            }
        case .sessionChanged, .noActiveSession, .recoverySuspended:
            if observesLifecycle {
                syncActive()
            } else {
                refreshActiveSelection()
            }
        case .ordinaryBreakActive:
            refreshBreakStatus()
        case .noNewTargets, .notAllowedForAllowList, .notAuthorized,
             .tokenCapExceeded, .transitionBusy, .unavailable:
            break
        }
        return outcome
    }

    func dismissTightenConfirmation() {
        tightenConfirmationMessage = nil
    }

    func dismissExtendConfirmation() {
        extendConfirmationMessage = nil
    }

    func refreshRemovalGuardOffPending() {
        let next: RemovalGuardOffPendingState
        if let active {
            let value = readRemovalGuardOffPending(active)
            next = RemovalGuardOffPendingState(pending: value.pending, until: value.until)
        } else {
            next = .none
        }
        if activeRemovalGuardOffPending != next {
            activeRemovalGuardOffPending = next
        }
    }

    private static func defaultRemovalGuardOffPending(
        for session: FlintActiveSession,
        clock: FlintClock
    ) -> (pending: Bool, until: Date?) {
        guard let defaults = UserDefaults.flintGroup else { return (false, nil) }
        if session.removalGuard == true,
           case let .value(value, _) = FlintRemovalGuardPreference.Store(
               defaults: defaults,
               key: FlintRemovalGuardPreference.key
           ).load(),
           value.deferredOffUntil != nil {
            return (true, session.stableLogicalEnd(clock: clock) ?? value.deferredOffUntil)
        }
        if let captured = session.allFiniteGuard,
           case let .value(value, _) = FlintRemovalGuardPreference.Store(
               defaults: defaults,
               key: FlintRemovalGuardPreference.allActiveBlocksKey
           ).load(),
           value.enabled, value.consentID == captured, value.deferredOffUntil != nil {
            return (true, session.stableLogicalEnd(clock: clock) ?? value.deferredOffUntil)
        }
        return (false, nil)
    }

    /// Commits monotonic duration extension through Core and synchronously refreshes
    /// `active`, `remaining`, Harder waits (`harderStop`/`breakWait`), Easy Break Budget
    /// suppression state (`refreshBreakStatus()`), and `.flintProtectionConfigurationChanged`
    /// (Adjustments 6 & 7).
    @discardableResult
    func extendActiveSession(
        expectedSessionID: String,
        additionalMinutes: Int
    ) -> FlintSessionExtendOutcome {
        #if DEBUG
        if let previewSession = active, previewSession.monitorName == "preview" {
            if let override = SessionTightenPreviewFixture.extendOutcomeOverride(session: previewSession) {
                return override
            }
            guard previewSession.id == expectedSessionID else { return .sessionChanged }
            guard previewSession.pomodoro == nil else { return .notAllowedForPomodoro }
            guard let oldEnd = previewSession.endsAt else { return .openEndedSession }
            guard ordinaryBreak == nil, !debugActiveBreakPreview else { return .ordinaryBreakActive }
            let guardOff = readRemovalGuardOffPending(previewSession)
            if guardOff.pending {
                return .removalGuardOffPending(until: guardOff.until)
            }
            guard additionalMinutes >= 1 else { return .nonPositiveDuration }
            let maxAddable = FlintSessionExtensionMath.maxAddableMinutes(for: previewSession, clock: sessionClock)
            guard let eval = FlintSessionExtensionMath.evaluate(
                for: previewSession,
                additionalMinutes: additionalMinutes,
                clock: sessionClock
            ), additionalMinutes <= maxAddable, eval.isWithinCap else {
                return .durationCapExceeded(
                    maxAddableMinutes: maxAddable,
                    maxDurationMinutes: FlintSessionExtensionMath.maxDurationMinutes
                )
            }
            let oldPlanned = previewSession.plannedDuration ?? oldEnd.timeIntervalSince(previewSession.startedAt)
            let updated = FlintActiveSession(
                id: previewSession.id,
                name: previewSession.name,
                startedAt: previewSession.startedAt,
                endsAt: eval.newEnd,
                breakLevel: previewSession.breakLevel,
                monitorName: previewSession.monitorName,
                plannedDuration: oldPlanned + TimeInterval(additionalMinutes) * 60,
                removalGuard: previewSession.removalGuard,
                allFiniteGuard: previewSession.allFiniteGuard,
                hardcoreGeneration: previewSession.hardcoreGeneration,
                pomodoro: previewSession.pomodoro,
                allowListMode: previewSession.allowListMode,
                typingChallenge: previewSession.typingChallenge
            )
            active = updated
            remaining = updated.logicalRemaining(clock: sessionClock) ?? eval.newRemaining
            harderStop = nil
            breakWait = nil
            breakRequest = nil
            confirmingBreak = false
            errorText = nil
            extendConfirmationMessage = Self.extendConfirmationText(
                session: updated,
                addedMinutes: additionalMinutes,
                clock: sessionClock
            )
            NotificationCenter.default.post(name: .flintProtectionConfigurationChanged, object: nil)
            return .extended(session: updated, previousEndsAt: oldEnd, addedMinutes: additionalMinutes)
        }
        #endif

        let outcome = extendSessionAction(expectedSessionID, additionalMinutes)
        switch outcome {
        case let .extended(extended, _, addedMinutes):
            active = extended
            remaining = extended.logicalRemaining(clock: sessionClock) ?? 0
            harderStop = nil
            breakWait = nil
            breakRequest = nil
            confirmingBreak = false
            errorText = nil
            extendConfirmationMessage = Self.extendConfirmationText(
                session: extended,
                addedMinutes: addedMinutes,
                clock: sessionClock
            )
            refreshBreakStatus()
            NotificationCenter.default.post(name: .flintProtectionConfigurationChanged, object: nil)
        case .sessionEnded:
            if observesLifecycle {
                controller.finishIfExpired()
                syncActive()
                refreshCompletion()
            }
        case .sessionChanged, .noActiveSession, .recoverySuspended:
            if observesLifecycle {
                syncActive()
            }
        case .ordinaryBreakActive:
            refreshBreakStatus()
        case .removalGuardOffPending:
            refreshRemovalGuardOffPending()
        case .nonPositiveDuration, .durationCapExceeded, .openEndedSession, .notAllowedForPomodoro,
             .notAuthorized, .transitionBusy,
             .armingFailed, .unavailable:
            break
        }
        return outcome
    }

    func setPendingWaitsForTesting(harderStop: HarderStop?, breakWait: HarderStop?) {
        self.harderStop = harderStop
        self.breakWait = breakWait
    }

    static func extendConfirmationText(
        session: FlintActiveSession,
        addedMinutes: Int,
        clock: FlintClock = .system
    ) -> String {
        let calendar = clock.calendar()
        let now = clock.now()
        guard let end = session.stableLogicalEnd(clock: clock) ?? session.endsAt else {
            return "Extended by \(addedMinutes) min"
        }
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateStyle = .none
        formatter.timeStyle = .short
        let time = formatter.string(from: end)
        if calendar.isDate(end, inSameDayAs: now) {
            return "Extended by \(addedMinutes) min · ends at \(time)"
        }
        return "Extended by \(addedMinutes) min · ends tomorrow, \(time)"
    }

    static let recoverySuspendedSessionEndedAnnouncement =
        "Protection is paused for Emergency Pass recovery, and this session ended."
    static let recoverySuspendedFallbackErrorText =
        "Protection is paused for Emergency Pass recovery. Resume protection in Flint first."

    static func extendErrorText(for outcome: FlintSessionExtendOutcome) -> String {
        switch outcome {
        case .extended:
            return ""
        case .nonPositiveDuration:
            return "Choose at least 1 minute to add."
        case let .durationCapExceeded(maxAddable, _):
            if maxAddable < 1 {
                return "This session is already at the 23h 59m maximum."
            }
            return "You can add up to \(maxAddable) more minutes (23h 59m maximum)."
        case .openEndedSession:
            return "This session runs until you stop it, so it doesn't have an end time to extend."
        case .notAllowedForPomodoro:
            return "Pomodoro sessions use fixed focus and rest rounds and can't be extended mid-chain."
        case .ordinaryBreakActive:
            return "Resume your session before extending it."
        case .recoverySuspended:
            return Self.recoverySuspendedFallbackErrorText
        case .notAuthorized:
            return "Restore Screen Time access before extending this session."
        case .unavailable:
            return "Protection state unavailable right now."
        case let .removalGuardOffPending(until):
            if let until {
                let time = until.formatted(date: .omitted, time: .shortened)
                return "App deletion restriction turns off at \(time). Re-enable it in Settings before extending this session."
            }
            return "App deletion restriction is turning off. Re-enable it in Settings before extending this session."
        case .transitionBusy:
            return "Flint is busy finishing another protection update. Try again in a moment."
        case .armingFailed:
            return "iOS couldn't schedule the new end time, so your current end time stayed unchanged. Try again."
        case .noActiveSession, .sessionEnded:
            return "This session ended."
        case .sessionChanged:
            return "Session updated."
        }
    }

    static func tightenConfirmationText(for outcome: FlintSessionTightenOutcome) -> String? {
        switch outcome {
        case let .applied(_, added, _):
            let summary = Self.summary(of: added)
            return summary.isEmpty ? "Added to this session." : "Added \(summary) to this session."
        case let .appliedDeferredToFocus(_, added, _):
            let summary = Self.summary(of: added)
            return summary.isEmpty
                ? "Added. They'll block when focus resumes."
                : "Added \(summary). They'll block when focus resumes."
        default:
            return nil
        }
    }

    static func count(of selection: FamilyActivitySelection) -> Int {
        selection.applicationTokens.count
            + selection.categoryTokens.count
            + selection.webDomainTokens.count
    }

    static func summary(of selection: FamilyActivitySelection) -> String {
        var parts: [String] = []
        let apps = selection.applicationTokens.count
        let categories = selection.categoryTokens.count
        let sites = selection.webDomainTokens.count
        if apps > 0 { parts.append("\(apps) \(apps == 1 ? "app" : "apps")") }
        if categories > 0 { parts.append("\(categories) \(categories == 1 ? "category" : "categories")") }
        if sites > 0 { parts.append("\(sites) \(sites == 1 ? "site" : "sites")") }
        return parts.joined(separator: " · ")
    }

    var canStopActive: Bool {
        guard let active else { return false }
        return controller.canStop(active)
    }

    /// 0…1 through the active session; drives the ember along its arc.
    var progress: Double {
        guard let active, let endsAt = active.endsAt else { return 0 }
        let total = active.plannedDuration ?? endsAt.timeIntervalSince(active.startedAt)
        guard total > 0 else { return 1 }
        return min(1, max(0, 1 - remaining / total))
    }

    func persistSelection() {
        persistBlockSelection(selection)
    }

    /// Set when a Hardcore start needs the user's explicit confirmation of its rights (ADR-012
    /// §2); the sheet asks, then calls `confirmPendingStart()` (or `start(confirmed: true)`).
    @Published var confirmingHardcore = false
    @Published var pendingStartConfirmation: FlintSessionConfirmationReason?

    /// One id per start attempt, so a double tap or the confirm-then-start path returns the
    /// session it already started instead of minting another deadline (PC-03).
    private var startRequestID = UUID().uuidString
    private struct StartAttempt {
        let selection: FamilyActivitySelection
        let duration: TimeInterval
        let level: BreakLevel
        let source: FlintSessionSource
        let allowList: Bool
        let typingChallenge: Bool
        let token: FlintSessionStartToken
        let pomodoro: FlintPomodoroPlan?
    }
    private var startAttempt: StartAttempt?

    /// The chain the Pomodoro controls describe, or nil when they are out of bounds (the sheet
    /// explains and the start is refused).
    var pomodoroPlan: FlintPomodoroPlan? {
        guard isPomodoro else { return nil }
        return FlintPomodoroPlan(focusMinutes: pomodoroFocusMinutes, restMinutes: pomodoroRestMinutes,
            rounds: pomodoroRounds, longRestMinutes: pomodoroLongRestMinutes,
            longRestEvery: pomodoroLongRestEvery)
    }

    /// The start button's length: the whole chain in Pomodoro mode.
    var committedMinutes: Int {
        pomodoroPlan.map(\.totalMinutes) ?? durationMinutes
    }

    func confirmPendingStart(reason explicitReason: FlintSessionConfirmationReason? = nil) {
        let reason = explicitReason ?? pendingStartConfirmation
        pendingStartConfirmation = nil
        confirmingHardcore = false
        switch reason {
        case .hardcoreStart:
            start(confirmed: true, replacementConfirmed: false)
        case .replaceRunning, .replaceAfterHarderWait:
            start(confirmed: false, replacementConfirmed: true)
        case .hardcoreReplacing, .hardcoreReplacingAfterHarderWait:
            start(confirmed: true, replacementConfirmed: true)
        case nil:
            start(confirmed: true)
        }
    }

    func cancelPendingStartConfirmation() {
        pendingStartConfirmation = nil
        confirmingHardcore = false
    }

    func start(confirmed: Bool = false, replacementConfirmed: Bool? = nil) {
        defer { NotificationCenter.default.post(name: .flintProtectionConfigurationChanged, object: nil) }
        errorText = nil
        needsProtectionResume = false
        do {
            let plan = pomodoroPlan
            if isPomodoro && plan == nil {
                errorText = "These Pomodoro settings aren't valid. Focus is 5–120 minutes, rest 1–60, and 2–8 rounds."
                return
            }
            let hasAnyConfirmation = confirmed || replacementConfirmed == true
            if startAttempt == nil || !hasAnyConfirmation {
                // A chain is a Pomodoro cause (policy kind and history source), whatever selection
                // it blocks. A preset is a block-list selection; an allow list is never one.
                let source: FlintSessionSource = plan != nil ? .pomodoro
                    : (!allowListMode && appliedGroupSelection == startSelection ? .preset : .manual)
                let duration = plan?.totalDuration ?? TimeInterval(durationMinutes * 60)
                let token = try controller.prepareStartToken(selection: startSelection, duration: duration,
                    breakLevel: breakLevel, source: source, origin: .appUI,
                    route: "app-ui.session", operationID: startRequestID,
                    pomodoro: plan, allowList: allowListMode)
                startAttempt = StartAttempt(selection: startSelection, duration: duration, level: breakLevel,
                    source: source, allowList: allowListMode,
                    typingChallenge: breakLevel == .harder && FlintTypingChallengePreference.isEnabled,
                    token: token, pomodoro: plan)
            }
            guard let attempt = startAttempt else { return }
            active = try controller.startBlockNow(
                selection: attempt.selection,
                duration: attempt.duration,
                breakLevel: attempt.level,
                name: attempt.pomodoro == nil ? "Focus" : "Pomodoro",
                source: attempt.source,
                origin: .appUI,
                requestID: attempt.token.operationID,
                expectedRevision: attempt.token.expectedRevision,
                confirmed: confirmed,
                replacementConfirmed: replacementConfirmed,
                pomodoro: attempt.pomodoro,
                allowList: attempt.allowList,
                typingChallenge: attempt.typingChallenge
            )
            if let plan = attempt.pomodoro { savePomodoroCadence(plan) }
            startRequestID = UUID().uuidString
            startAttempt = nil
            pendingStartConfirmation = nil
            confirmingHardcore = false
            startTicking()
        } catch let FlintSessionError.needsConfirmation(reason) {
            pendingStartConfirmation = reason
            confirmingHardcore = true
        } catch let error as FlintSessionError where error == .staleStartRevision || error == .conflictingStartRequest {
            startAttempt = nil
            startRequestID = UUID().uuidString
            errorText = error.localizedDescription
        } catch FlintSessionError.resumeProtectionFirst {
            needsProtectionResume = true
            errorText = "Resume protection first"
        } catch let error as FlintSessionError where allowListMode {
            // The block-list copy for a cap ("use a category instead") is wrong for a kept-apps
            // list: say to choose fewer apps instead.
            if case let .tooManyTokens(count, cap) = error {
                errorText = FlintSelectionIssue.tooManyTokens(count: count, cap: cap).message(for: .allowList)
            } else if error == .emptyAllowList {
                errorText = FlintSelectionIssue.emptyAllowList.message
            } else {
                errorText = error.localizedDescription
            }
        } catch {
            errorText = (error as? LocalizedError)?.errorDescription ?? "\(error)"
        }
    }

    private func savePomodoroCadence(_ plan: FlintPomodoroPlan) {
        FlintPomodoroConfig(focusMinutes: plan.focusMinutes, breakMinutes: plan.restMinutes,
            rounds: plan.rounds, longRestMinutes: plan.longRestMinutes,
            longRestEvery: plan.longRestEvery).save()
    }

    /// The session screen's "End session". Easy ends now (the tap is the confirmation); Harder
    /// starts or resumes its persisted wait; Hardcore is refused.
    func stop() {
        guard let active else { return }
        cancelBreak()
        apply(controller.requestStop(route: .manualStop, confirmed: active.breakLevel == .easy))
    }

    func requestBreak() {
        if harderStop != nil { cancelStop() }
        applyBreak(controller.requestBreak())
    }

    func confirmBreak() {
        guard let breakRequest else { return }
        applyBreak(controller.confirmBreak(breakRequest))
    }

    func cancelBreak() {
        if let breakRequest { controller.cancelBreak(breakRequest) }
        breakRequest = nil; breakWait = nil; confirmingBreak = false
    }

    func resumeBreakNow() {
        guard let ordinaryBreak else { return }
        let outcome = resumeOrdinaryBreak(ordinaryBreak.grant.id)
        refreshBreakStatus()
        notificationCenter.post(name: .flintProtectionConfigurationChanged, object: self)
        switch outcome {
        case .ended: break
        case .applying: resumingBreak = true
        case .unavailable: errorText = "Access unavailable"
        }
    }

    // MARK: Easy Session Break Budget local zero-I/O cooldown tracking (`A6`, `N2`)
    @Published private(set) var breakCooldownRemaining: TimeInterval = 0
    @Published private(set) var breakCooldownRemainingCount: Int?
    private var breakCooldownAnchor: (monotonic: TimeInterval, remaining: TimeInterval)?
    var hasBreakCooldownAnchorForTesting: Bool { breakCooldownAnchor != nil }
    var monotonicNow: () -> TimeInterval = { FlintClock.system.monotonic() }
    var sessionClock: FlintClock = .system

    var isInPomodoroRest: Bool {
        pomodoroPhase?.isRest == true
    }

    var isBreakCooldownSuppressedBySessionEnd: Bool {
        guard let active, active.endsAt != nil, breakCooldownRemaining > 0 else { return false }
        return breakCooldownRemaining >= remaining
    }

    var breakCooldownStatusLine: String? {
        guard breakCooldownRemaining > 0 else { return nil }
        if isBreakCooldownSuppressedBySessionEnd {
            return "No more breaks before this session ends"
        }
        let clock = FlintOrdinaryGrantState.EasyBreakBudget.clockText(breakCooldownRemaining)
        let count = max(1, breakCooldownRemainingCount ?? 1)
        let label = count == 1 ? "1 break left" : "\(count) breaks left"
        return "Next break in \(clock) · \(label)"
    }

    #if DEBUG
    @Published private(set) var debugActiveBreakPreview = false

    func applyEasyBreakBudgetFixtureIfPresent(
        arguments: [String] = ProcessInfo.processInfo.arguments
    ) {
        guard let fixture = EasyBreakBudgetPreviewFixture.load(arguments: arguments) else { return }
        applyEasyBreakBudgetFixture(fixture)
    }

    func applyEasyBreakBudgetFixture(_ fixture: EasyBreakBudgetPreviewFixture.Snapshot) {
        active = fixture.session
        remaining = fixture.remaining
        pomodoroPhase = fixture.pomodoroPhase
        phaseRemaining = fixture.phaseRemaining
        breakPreview = fixture.preview
        breakRemaining = fixture.breakRemaining
        debugActiveBreakPreview = fixture.isActiveBreak
        projectCooldownFromPreview(fixture.preview)
    }
    #endif

    private func clearLocalBreakCooldown() {
        breakCooldownRemaining = 0
        breakCooldownRemainingCount = nil
        breakCooldownAnchor = nil
    }

    private func projectCooldownFromPreview(_ preview: FlintOrdinaryBreakPreview) {
        if case let .easyCooldown(cooldown, remainingBreaks) = preview.kind, cooldown > 0 {
            breakCooldownRemaining = cooldown
            breakCooldownRemainingCount = remainingBreaks
            breakCooldownAnchor = (monotonicNow(), cooldown)
        } else {
            breakCooldownRemaining = 0
            breakCooldownRemainingCount = preview.remainingBreaks
            breakCooldownAnchor = nil
        }
    }

    func refreshBreakStatus(
        preservingActiveBreak preservedBreak: (record: FlintOrdinaryGrantState.Record, remaining: TimeInterval)? = nil
    ) {
        guard active?.monitorName != "preview" else { return }
        let status = readBreakStatus()
        let preview = readBreakPreview()
        if let record = status.record {
            ordinaryBreak = record
            #if DEBUG
            if !debugActiveBreakPreview {
                breakRemaining = record.remaining(at: .init(clock: sessionClock))
            }
            #else
            breakRemaining = record.remaining(at: .init(clock: sessionClock))
            #endif
        } else if let preservedBreak, preview == .unavailable || preview.kind == .activeGrant {
            // Transient ledger `.busy` lock contention or split-read right after confirming a break
            // must not wipe the freshly confirmed active break or hide "Resume now".
            ordinaryBreak = preservedBreak.record
            breakRemaining = preservedBreak.remaining
        } else {
            ordinaryBreak = nil
            #if DEBUG
            if !debugActiveBreakPreview {
                breakRemaining = 0
            }
            #else
            breakRemaining = 0
            #endif
        }
        breakPreview = preview
        projectCooldownFromPreview(preview)
        resumingBreak = status.isRestoring
        if let notice = status.notice, let id = status.noticeID, id != readNoticeAcknowledgement() {
            breakNotice = notice.message; breakNoticeID = id
        } else if breakNoticeID == readNoticeAcknowledgement() { breakNotice = nil; breakNoticeID = nil }
    }

    func acknowledgeBreakNotice() {
        if let breakNoticeID { saveNoticeAcknowledgement(breakNoticeID) }
        breakNotice = nil; breakNoticeID = nil
    }

    func applyBreak(_ outcome: FlintBreakOutcome) {
        errorText = nil
        switch outcome {
        case let .waiting(request, remaining, total):
            breakRequest = request; breakWait = .waiting(until: Date().addingTimeInterval(remaining), total: total)
            breakPreview = readBreakPreview()
            confirmingBreak = false
        case let .confirmation(request):
            breakRequest = request
            if let breakWait { self.breakWait = .ready(total: breakWait.total) }
            else { confirmingBreak = true }
        case let .active(record, remaining):
            breakRequest = nil; breakWait = nil; confirmingBreak = false
            ordinaryBreak = record; breakRemaining = remaining
            refreshBreakStatus(preservingActiveBreak: (record, remaining))
            notificationCenter.post(name: .flintProtectionConfigurationChanged, object: self)
        case let .ended(reason):
            breakRequest = nil; breakWait = nil; confirmingBreak = false
            if reason != .reboot && reason != .carrierFailed { errorText = reason.message }
            refreshBreakStatus()
            notificationCenter.post(name: .flintProtectionConfigurationChanged, object: self)
        case let .refused(error):
            errorText = error.localizedDescription
            if error == .pendingMismatch || error == .expiredRequest { cancelBreak() }
            switch error {
            case .easyCooldown, .easyBudgetExhausted:
                refreshBreakStatus()
            default:
                break
            }
        }
    }

    /// The final confirmation once a Harder wait has passed.
    func confirmStop() {
        apply(controller.requestStop(route: .manualStop, confirmed: true))
    }

    /// "I'm good, go back": cancels the wait without counting it.
    func cancelStop() {
        controller.cancelPendingStop()
        harderStop = nil
    }

    private func apply(_ outcome: FlintSessionStopOutcome) {
        switch outcome {
        case .stopped:
            NotificationCenter.default.post(name: .flintProtectionConfigurationChanged, object: nil)
            active = nil
            remaining = 0
            harderStop = nil
            clearLocalBreakCooldown()
            timer?.invalidate()
        case let .waiting(left):
            let total: TimeInterval
            if case let .waiting(_, previous)? = harderStop { total = max(previous, left) } else { total = left }
            harderStop = .waiting(until: Date().addingTimeInterval(left), total: total)
        case .readyToConfirm:
            harderStop = .ready(total: harderStop.map(\.total) ?? 60)
        case .needsConfirmation:
            break
        case .denied:
            harderStop = nil
            errorText = "Hardcore session — it can't be stopped early. It ends on its own, or use the Emergency Pass."
        case .notApplicable:
            harderStop = nil
            active = controller.activeSession
        case .unavailable:
            harderStop = nil
            errorText = "Flint couldn't read its protection state, so nothing was changed."
        }
    }

    /// The shared pass sheet already committed/released through the ledger controller.
    func emergencyPassDidApply() {
        errorText = nil
        NotificationCenter.default.post(name: .flintProtectionConfigurationChanged, object: nil)
        active = controller.activeSession
        remaining = 0
        clearLocalBreakCooldown()
        timer?.invalidate()
    }

    func resumeProtectionNow() {
        switch FlintEmergencyPassController().resumeNow() {
        case .success:
            needsProtectionResume = false
            errorText = nil
            NotificationCenter.default.post(name: .flintProtectionConfigurationChanged, object: nil)
        case let .failure(error): errorText = error.localizedDescription
        }
    }

    private func startTicking() {
        timer?.invalidate()
        guard observesLifecycle else { return }
        guard active != nil else { remaining = 0; return }
        tick()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
    }

    func reconcileBreakIfNeeded() async {
        guard !breakReconcilePending,
              resumingBreak || ordinaryBreak.map({ $0.remaining(at: .init(clock: .system)) <= 0 }) == true else { return }
        breakReconcilePending = true
        await reconcileOrdinaryBreak()
        breakReconcilePending = false
        refreshBreakStatus()
        NotificationCenter.default.post(name: .flintProtectionConfigurationChanged, object: nil)
    }

    func tick() {
        guard let active else { remaining = 0; pomodoroPhase = nil; phaseRemaining = 0; return }
        let wasInPomodoroRest = isInPomodoroRest
        // Logical time, as enforcement uses it: a wall-clock change can't end the UI's block
        // while shields stay armed (ADR-012 §9).
        remaining = active.logicalRemaining(clock: sessionClock) ?? 0
        // The chain's phase ticks from the same trusted elapsed time as enforcement (F01).
        if active.pomodoro != nil {
            let phase = active.pomodoroPhase(clock: sessionClock)?.phase
            pomodoroPhase = phase
            let elapsed = active.pomodoroElapsed(clock: sessionClock) ?? 0
            phaseRemaining = phase.map { max(0, $0.end - elapsed) } ?? 0
        } else {
            pomodoroPhase = nil
            phaseRemaining = 0
        }
        #if DEBUG
        if !debugActiveBreakPreview {
            breakRemaining = ordinaryBreak?.remaining(at: .init(clock: sessionClock)) ?? 0
        }
        #else
        breakRemaining = ordinaryBreak?.remaining(at: .init(clock: sessionClock)) ?? 0
        #endif
        var needsBreakRefresh = wasInPomodoroRest != isInPomodoroRest
        if let anchor = breakCooldownAnchor {
            let elapsed = max(0, monotonicNow() - anchor.monotonic)
            let next = max(0, anchor.remaining - elapsed)
            breakCooldownRemaining = next
            if next <= 0 {
                breakCooldownAnchor = nil
                needsBreakRefresh = true
            }
        }
        if resumingBreak || (ordinaryBreak != nil && breakRemaining <= 0) {
            Task { [weak self] in await self?.reconcileBreakIfNeeded() }
        }
        if active.isLogicallyExpired(clock: sessionClock) {
            // On a real device the monitor clears the shield; mirror that here for the UI and as
            // a fallback (the Simulator doesn't run the monitor extension).
            controller.finishIfExpired()
            NotificationCenter.default.post(name: .flintProtectionConfigurationChanged, object: nil)
            self.active = nil
            remaining = 0
            clearLocalBreakCooldown()
            timer?.invalidate()
            refreshCompletion()
            return
        }
        if needsBreakRefresh {
            refreshBreakStatus()
        }
    }

    /// Reconstructs completion after process death; acknowledgement lives only in host defaults.
    private func refreshCompletion() {
        let history = FocusHistoryModel.shared
        history.refresh { [weak self] summary in
            guard let self, self.active == nil, self.finished == nil,
                  let session = history.completionToPresent(in: summary) else { return }
            self.finished = Finished(id: session.id, name: session.name, focusedSeconds: session.focusedSeconds,
                                     todaySeconds: summary.days.last?.focusedSeconds, isPreview: history.isPreview,
                                     historyDegraded: summary.availability == .degraded,
                                     roundsText: session.roundsText)
        }
    }
}

extension SessionViewModel.HarderStop {
    var total: TimeInterval {
        switch self {
        case let .waiting(_, total), let .ready(total): return total
        }
    }
}
