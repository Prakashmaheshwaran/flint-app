import Foundation
import UserNotifications
#if os(iOS) && canImport(FamilyControls) && canImport(DeviceActivity) && canImport(ManagedSettings)
import FamilyControls
import DeviceActivity
import ManagedSettings
#endif

/// Injectable host-only environment for opt-in break-ending and pre-block schedule heads-up
/// notifications (`foqos#650`). All loaders are strictly read-only and never mutate
/// `FlintRuleStoreLock` or `FlintArmingHealth`.
public struct FlintHeadsUpNotificationEnvironment: @unchecked Sendable {
    public var instant: () -> FlintLedgerInstant
    public var loadOrdinaryGrants: () -> FlintOrdinaryGrantState?
    public var passRecoveryGate: (FlintLedgerInstant) -> FlintPassRecoveryGate
    #if os(iOS) && canImport(FamilyControls) && canImport(DeviceActivity) && canImport(ManagedSettings)
    public var loadSchedules: (Date) -> [FlintScheduleRule]?
    public var isScheduleArmable: (FlintScheduleRule) -> Bool
    public var ruleClock: () -> FlintClock
    #endif

    #if os(iOS) && canImport(FamilyControls) && canImport(DeviceActivity) && canImport(ManagedSettings)
    public init(
        instant: @escaping () -> FlintLedgerInstant = { FlintLedgerInstant(clock: .system) },
        loadOrdinaryGrants: @escaping () -> FlintOrdinaryGrantState? = Self.liveLoadOrdinaryGrants,
        passRecoveryGate: @escaping (FlintLedgerInstant) -> FlintPassRecoveryGate = { FlintPassRecoveryGate.read(at: $0) },
        loadSchedules: @escaping (Date) -> [FlintScheduleRule]? = Self.liveLoadSchedules,
        isScheduleArmable: @escaping (FlintScheduleRule) -> Bool = Self.liveIsScheduleArmable,
        ruleClock: @escaping () -> FlintClock = { .system }
    ) {
        self.instant = instant
        self.loadOrdinaryGrants = loadOrdinaryGrants
        self.passRecoveryGate = passRecoveryGate
        self.loadSchedules = loadSchedules
        self.isScheduleArmable = isScheduleArmable
        self.ruleClock = ruleClock
    }
    #else
    public init(
        instant: @escaping () -> FlintLedgerInstant = { FlintLedgerInstant(clock: .system) },
        loadOrdinaryGrants: @escaping () -> FlintOrdinaryGrantState? = Self.liveLoadOrdinaryGrants,
        passRecoveryGate: @escaping (FlintLedgerInstant) -> FlintPassRecoveryGate = { FlintPassRecoveryGate.read(at: $0) }
    ) {
        self.instant = instant
        self.loadOrdinaryGrants = loadOrdinaryGrants
        self.passRecoveryGate = passRecoveryGate
    }
    #endif

    public static let live = FlintHeadsUpNotificationEnvironment()

    public static func liveLoadOrdinaryGrants() -> FlintOrdinaryGrantState? {
        guard case let .success(state)? = FlintProtectionLedger.appGroup()?.peek() else { return nil }
        return state.ordinaryGrants ?? FlintOrdinaryGrantState()
    }

    #if os(iOS) && canImport(FamilyControls) && canImport(DeviceActivity) && canImport(ManagedSettings)
    public static func liveLoadSchedules(at now: Date) -> [FlintScheduleRule]? {
        guard let defaults = UserDefaults.flintGroup else { return nil }
        let ledgerState: FlintLedgerState?
        if case let .success(state)? = FlintProtectionLedger.appGroup()?.peek() {
            ledgerState = state
        } else {
            ledgerState = nil
        }
        return FlintSleepPair.access(defaults, recover: false, readOnlyScope: true) {
            FlintDesiredRules.load(
                FlintScheduleRule.self,
                key: .schedules,
                from: defaults,
                at: now,
                migrating: false,
                ledgerState: { ledgerState }
            )
        } ?? nil
    }

    public static func liveIsScheduleArmable(_ rule: FlintScheduleRule) -> Bool {
        FlintSelectionValidation.armIssue(
            for: rule.selection,
            context: rule.allowListMode ? .allowList : .blockList
        ) == nil
    }
    #endif
}

/// Pure break-ending warning candidate selected from a single monotonic `FlintLedgerInstant` sample.
public struct FlintBreakWarningSlot: Equatable, Sendable {
    public let grantID: String
    public let identifier: String
    public let fireDate: Date
    public let remaining: TimeInterval
}

/// Pure pre-block schedule warning slot. Carries only opaque UTC timing and identifier (zero
/// rule/app/site/category strings).
public struct FlintPreBlockWarningSlot: Equatable, Sendable {
    public let identifier: String
    public let startDate: Date
    public let fireDate: Date
}

/// Pure break-ending warning planner (1-slot earliest-ending cap, monotonic remaining authority).
public enum FlintBreakWarningPlanner {
    public static func select(
        from grants: FlintOrdinaryGrantState,
        at instant: FlintLedgerInstant,
        leadTime: TimeInterval = FlintCompletionNotifier.breakEndingLeadTime
    ) -> FlintBreakWarningSlot? {
        guard grants.isValid, FlintOrdinaryGrantState.validObservation(instant) else { return nil }
        var best: FlintBreakWarningSlot?
        for record in grants.records {
            guard record.endReason == nil, !record.applicationPending else { continue }
            let remaining = record.remaining(at: instant)
            guard remaining.isFinite, remaining > leadTime else { continue }
            let rawFireDate = instant.wall.addingTimeInterval(remaining - leadTime)
            guard rawFireDate > instant.wall else { continue }
            let fireDate = Date(timeIntervalSince1970: ceil(rawFireDate.timeIntervalSince1970))
            guard fireDate > instant.wall else { continue }
            let candidate = FlintBreakWarningSlot(
                grantID: record.grant.id,
                identifier: FlintCompletionNotifier.breakEndingPrefix + record.grant.id,
                fireDate: fireDate,
                remaining: remaining
            )
            if let current = best {
                if candidate.remaining < current.remaining ||
                    (candidate.remaining == current.remaining && candidate.grantID < current.grantID) {
                    best = candidate
                }
            } else {
                best = candidate
            }
        }
        return best
    }
}

#if os(iOS) && canImport(FamilyControls) && canImport(DeviceActivity) && canImport(ManagedSettings)
/// Pure pre-block schedule warning planner. Reuses `FlintScheduleRule.displaySchedule(at:clock:)`
/// so DST, timezone, overnight, and one-shot windows match enforcement exactly.
public enum FlintPreBlockSchedulePlanner {
    public static func plan(
        rules: [FlintScheduleRule],
        now: Date,
        instant: FlintLedgerInstant,
        clock: FlintClock = .system,
        isArmable: (FlintScheduleRule) -> Bool = {
            FlintSelectionValidation.armIssue(
                for: $0.selection,
                context: $0.allowListMode ? .allowList : .blockList
            ) == nil
        },
        leadTime: TimeInterval = FlintCompletionNotifier.preBlockLeadTime,
        horizon: TimeInterval = FlintCompletionNotifier.preBlockHorizon,
        coalesceWindow: TimeInterval = FlintCompletionNotifier.preBlockCoalesceWindow,
        maxSlots: Int = FlintCompletionNotifier.maxPreBlockSlots
    ) -> [FlintPreBlockWarningSlot] {
        guard now.timeIntervalSince1970.isFinite, maxSlots > 0 else { return [] }
        let minStart = now.addingTimeInterval(leadTime)
        let maxStart = now.addingTimeInterval(horizon)
        var candidates: [(start: Date, fireDate: Date)] = []

        for rule in rules {
            guard rule.enabled else { continue }
            // Exclude all Sleep Mode rules (`sleep.night`, `sleep.morning`) in v1 so Morning Assist
            // never buzzes 5 minutes before wake time.
            guard !rule.id.hasPrefix("sleep.") else { continue }
            guard rule.protection?.queuedChange == nil else { continue }
            guard rule.validationIssue == nil else { continue }
            guard rule.protection?.timeAnchor?.isValid != false else { continue }
            guard isArmable(rule) else { continue }

            var delayMaturesAt: Date?
            if let delay = rule.protection?.pendingEditDelay {
                guard delay.isValid, !delay.isCorrupt,
                      delay.status != .readyForHostDelete,
                      delay.status != .deleteVetoed else {
                    continue
                }
                let remaining = delay.anchor.remaining(at: instant)
                guard remaining.isFinite else { continue }
                delayMaturesAt = now.addingTimeInterval(remaining)
            }

            let projection = rule.displaySchedule(at: now, clock: clock)
            for interval in projection.upcoming {
                let start = interval.start
                guard start > minStart, start <= maxStart else { continue }
                if let maturesAt = delayMaturesAt, start >= maturesAt { continue }
                let rawFire = start.addingTimeInterval(-leadTime)
                let fireDate = Date(timeIntervalSince1970: ceil(rawFire.timeIntervalSince1970))
                guard fireDate > now else { continue }
                candidates.append((start: start, fireDate: fireDate))
            }
        }

        candidates.sort {
            if $0.start != $1.start { return $0.start < $1.start }
            return $0.fireDate < $1.fireDate
        }

        var kept: [FlintPreBlockWarningSlot] = []
        var lastKeptStart: Date?
        var usedIdentifiers: Set<String> = []
        for candidate in candidates {
            if let last = lastKeptStart, candidate.start.timeIntervalSince(last) <= coalesceWindow {
                continue
            }
            let epochSeconds = Int(candidate.fireDate.timeIntervalSince1970)
            let identifier = FlintCompletionNotifier.preBlockPrefix + String(epochSeconds)
            if usedIdentifiers.contains(identifier) { continue }
            kept.append(FlintPreBlockWarningSlot(
                identifier: identifier,
                startDate: candidate.start,
                fireDate: candidate.fireDate
            ))
            lastKeptStart = candidate.start
            usedIdentifiers.insert(identifier)
            if kept.count >= maxSlots { break }
        }
        return kept
    }
}
#endif

/// Internal queue-confined state for break-ending and pre-block heads-up warnings.
/// Isolated from `FlintCompletionNotifier`'s session-completion fields for clean modularity.
final class FlintHeadsUpState {
    struct PendingBreakRequest {
        let token: UUID
        let request: UNNotificationRequest
        var readyToDispatch: Bool
    }

    var breakGenerations: [String: UUID] = [:]
    var breakPendingRequests: [String: PendingBreakRequest] = [:]
    var breakInFlight: Set<String> = []
    var breakScheduledFireDates: [String: Date] = [:]

    var preBlockGeneration: UUID?
    var preBlockDesiredIDs: Set<String> = []
}

extension FlintCompletionNotifier {
    public static let breakEndingPreferenceKey = "flint.notifications.breakEndingWarningEnabled"
    public static let preBlockPreferenceKey = "flint.notifications.preBlockScheduleWarningEnabled"
    public static let breakEndingPrefix = "flint.break.ending."
    public static let preBlockPrefix = "flint.schedule.preblock."

    public static let breakEndingLeadTime: TimeInterval = 60
    public static let breakEndingDedupeTolerance: TimeInterval = 2.0
    public static let preBlockLeadTime: TimeInterval = 300
    public static let preBlockCoalesceWindow: TimeInterval = 60.0
    public static let preBlockHorizon: TimeInterval = 7 * 86_400
    public static let maxPreBlockSlots = 16

    public static let breakEndingTitle = "Break ends in 1 minute"
    public static let breakEndingBody = "Protection resumes automatically when your break ends."
    public static let preBlockTitle = "Scheduled block starts in 5 minutes"
    public static let preBlockBody = "Open Flint if you need to check your upcoming schedule."

    /// Strictly default-OFF when absent (`UserDefaults.bool(forKey:)` returns `false`).
    public var isBreakEndingEnabled: Bool {
        defaults.bool(forKey: Self.breakEndingPreferenceKey)
    }

    /// Strictly default-OFF when absent (`UserDefaults.bool(forKey:)` returns `false`).
    public var isPreBlockEnabled: Bool {
        defaults.bool(forKey: Self.preBlockPreferenceKey)
    }

    public func setBreakEndingEnabled(_ enabled: Bool) {
        guard isHost else { return }
        defaults.set(enabled, forKey: Self.breakEndingPreferenceKey)
        if enabled {
            reconcileBreakWarnings()
        } else {
            cancelAllBreakWarnings()
        }
    }

    public func setPreBlockEnabled(_ enabled: Bool) {
        guard isHost else { return }
        defaults.set(enabled, forKey: Self.preBlockPreferenceKey)
        if enabled {
            rebuildPreBlockWarnings()
        } else {
            cancelAllPreBlockWarnings()
        }
    }

    /// Explicit user tap-on handler for Break ending warning. Requests OS permission once if
    /// `.notDetermined`, persists ONLY `breakEndingWarningEnabled` on grant (never overwriting
    /// `sessionCompletionEnabled` or `preBlockScheduleWarningEnabled`), and never re-prompts if denied.
    public func enableBreakEndingWithPermission(_ completion: @escaping (Bool) -> Void = { _ in }) {
        guard isHost else { completion(false); return }
        requestPermission { [weak self] granted in
            guard let self else { completion(false); return }
            if granted { self.setBreakEndingEnabled(true) }
            completion(granted)
        }
    }

    /// Explicit user tap-on handler for Upcoming schedule warning. Requests OS permission once if
    /// `.notDetermined`, persists ONLY `preBlockScheduleWarningEnabled` on grant (never overwriting
    /// `sessionCompletionEnabled` or `breakEndingWarningEnabled`), and never re-prompts if denied.
    public func enablePreBlockWithPermission(_ completion: @escaping (Bool) -> Void = { _ in }) {
        guard isHost else { completion(false); return }
        requestPermission { [weak self] granted in
            guard let self else { completion(false); return }
            if granted { self.setPreBlockEnabled(true) }
            completion(granted)
        }
    }

    /// Reconciles both opt-in heads-up families from the host app after protection layers commit.
    public func reconcileHeadsUpWarnings(at nowOverride: Date? = nil) {
        guard isHost else { return }
        reconcileBreakWarnings()
        rebuildPreBlockWarnings(at: nowOverride)
    }

    /// Reconciles the single earliest-ending break warning (1-slot cap, monotonic remaining,
    /// `<= 2.0s` dedupe, generation-safe same-grant reschedule).
    public func reconcileBreakWarnings() {
        guard isHost else { return }
        queue.async { [self] in
            guard isBreakEndingEnabled else {
                cancelAllBreakWarningsOnQueue()
                return
            }
            let instant = headsUpEnvironment.instant()
            guard let grants = headsUpEnvironment.loadOrdinaryGrants() else {
                // Storage/ledger unreadable: skip mutation and preserve last-valid pending request.
                return
            }
            guard let slot = FlintBreakWarningPlanner.select(from: grants, at: instant) else {
                cancelAllBreakWarningsOnQueue()
                return
            }

            // Enforce 1-slot cap: clear tracking for any other grant IDs and remove any stale
            // `flint.break.ending.*` identifiers not matching the winning grant.
            let grantID = slot.grantID
            let keepID = slot.identifier
            for otherID in Array(headsUp.breakGenerations.keys) where otherID != grantID {
                headsUp.breakGenerations.removeValue(forKey: otherID)
                headsUp.breakPendingRequests.removeValue(forKey: otherID)
                headsUp.breakScheduledFireDates.removeValue(forKey: otherID)
            }
            cancelOtherBreakIdentifiersOnQueue(keeping: keepID)

            // Skip redundant re-add on routine foreground reconciles when fire time drift <= 2.0s.
            if let existingFire = headsUp.breakScheduledFireDates[grantID],
               headsUp.breakGenerations[grantID] != nil,
               abs(existingFire.timeIntervalSince(slot.fireDate)) <= Self.breakEndingDedupeTolerance {
                return
            }

            let token = UUID()
            let request = Self.makeBreakEndingRequest(slot: slot)
            headsUp.breakGenerations[grantID] = token
            headsUp.breakPendingRequests[grantID] = .init(token: token, request: request, readyToDispatch: false)
            headsUp.breakScheduledFireDates[grantID] = slot.fireDate

            center.authorizationStatus { [weak self] status in
                guard let self else { return }
                self.queue.async {
                    guard self.headsUp.breakGenerations[grantID] == token else { return }
                    guard Self.isAuthorized(status), self.isBreakEndingEnabled else {
                        let hadInFlight = self.headsUp.breakInFlight.contains(grantID)
                        self.headsUp.breakGenerations.removeValue(forKey: grantID)
                        self.headsUp.breakPendingRequests.removeValue(forKey: grantID)
                        self.headsUp.breakScheduledFireDates.removeValue(forKey: grantID)
                        if hadInFlight { self.center.cancel([request.identifier]) }
                        return
                    }
                    guard var pending = self.headsUp.breakPendingRequests[grantID],
                          pending.token == token else { return }
                    pending.readyToDispatch = true
                    self.headsUp.breakPendingRequests[grantID] = pending
                    // Serialize `center.add` per grantID so a same-grant reschedule while an older
                    // `add` is in flight deterministically re-dispatches the newer request on
                    // completion instead of cancelling or letting the older request win.
                    guard !self.headsUp.breakInFlight.contains(grantID) else { return }
                    self.dispatchBreakAddOnQueue(grantID: grantID, token: token, request: request)
                }
            }
        }
    }

    public func cancelAllBreakWarnings() {
        guard isHost else { return }
        queue.async { [self] in cancelAllBreakWarningsOnQueue() }
    }

    /// Rebuilds up to 16 coalesced pre-block schedule warnings. Respects Option A Strict Recovery
    /// Silence (`.suspended` cancels all; `.unavailable` preserves last-valid pending).
    public func rebuildPreBlockWarnings(at nowOverride: Date? = nil) {
        guard isHost else { return }
        #if os(iOS) && canImport(FamilyControls) && canImport(DeviceActivity) && canImport(ManagedSettings)
        queue.async { [self] in
            guard isPreBlockEnabled else {
                cancelAllPreBlockWarningsOnQueue()
                return
            }
            let rawInstant = headsUpEnvironment.instant()
            let now = nowOverride ?? rawInstant.wall
            let sampleInstant = nowOverride.map {
                FlintLedgerInstant(wall: $0, monotonic: rawInstant.monotonic, bootID: rawInstant.bootID)
            } ?? rawInstant

            switch headsUpEnvironment.passRecoveryGate(sampleInstant) {
            case .suspended:
                cancelAllPreBlockWarningsOnQueue()
                return
            case .unavailable:
                return
            case .enforcing:
                break
            }

            guard let rules = headsUpEnvironment.loadSchedules(now) else {
                return
            }

            let slots = FlintPreBlockSchedulePlanner.plan(
                rules: rules,
                now: now,
                instant: sampleInstant,
                clock: headsUpEnvironment.ruleClock(),
                isArmable: headsUpEnvironment.isScheduleArmable
            )

            guard !slots.isEmpty else {
                cancelAllPreBlockWarningsOnQueue()
                return
            }

            let token = UUID()
            let desiredIDs = Set(slots.map(\.identifier))
            headsUp.preBlockGeneration = token
            headsUp.preBlockDesiredIDs = desiredIDs

            center.authorizationStatus { [weak self] status in
                guard let self else { return }
                self.queue.async { [self] in
                    guard self.headsUp.preBlockGeneration == token, self.isPreBlockEnabled else { return }
                    guard Self.isAuthorized(status) else {
                        self.headsUp.preBlockGeneration = nil
                        self.headsUp.preBlockDesiredIDs.removeAll()
                        return
                    }
                    self.center.pendingIdentifiers { [weak self] identifiers in
                        guard let self else { return }
                        self.queue.async { [self] in
                            guard self.headsUp.preBlockGeneration == token, self.isPreBlockEnabled else { return }
                            let existingPreBlock = Set(identifiers.filter { $0.hasPrefix(Self.preBlockPrefix) })
                            let stale = existingPreBlock.subtracting(self.headsUp.preBlockDesiredIDs)
                            if !stale.isEmpty {
                                self.center.cancel(Array(stale).sorted())
                            }
                            for slot in slots where !existingPreBlock.contains(slot.identifier) {
                                let request = Self.makePreBlockRequest(slot: slot)
                                self.center.add(request) { [weak self] _ in
                                    guard let self else { return }
                                    self.queue.async {
                                        if !self.isPreBlockEnabled || !self.headsUp.preBlockDesiredIDs.contains(slot.identifier) {
                                            self.center.cancel([slot.identifier])
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
        #endif
    }

    public func cancelAllPreBlockWarnings() {
        guard isHost else { return }
        queue.async { [self] in cancelAllPreBlockWarningsOnQueue() }
    }

    // MARK: - Internal Queue Hooks Called From FlintCompletionNotifications.swift

    func handlePassUsedForHeadsUp() {
        headsUp.breakGenerations.removeAll()
        headsUp.breakPendingRequests.removeAll()
        headsUp.breakScheduledFireDates.removeAll()
        headsUp.preBlockGeneration = nil
        headsUp.preBlockDesiredIDs.removeAll()
        center.pendingIdentifiers { [weak self] ids in
            guard let self else { return }
            self.queue.async {
                let removable = ids.filter { identifier in
                    if identifier.hasPrefix(Self.breakEndingPrefix) {
                        let grantID = String(identifier.dropFirst(Self.breakEndingPrefix.count))
                        return self.headsUp.breakGenerations[grantID] == nil
                    }
                    if identifier.hasPrefix(Self.preBlockPrefix) {
                        return !self.headsUp.preBlockDesiredIDs.contains(identifier)
                    }
                    return false
                }
                if !removable.isEmpty { self.center.cancel(removable) }
            }
        }
    }

    func isStaleHeadsUpIdentifierOnStartup(
        _ identifier: String,
        recoveringBreakOptOut: Bool,
        recoveringPreBlockOptOut: Bool
    ) -> Bool {
        if identifier.hasPrefix(Self.breakEndingPrefix) {
            let grantID = String(identifier.dropFirst(Self.breakEndingPrefix.count))
            return !isBreakEndingEnabled || (recoveringBreakOptOut && headsUp.breakGenerations[grantID] == nil)
        }
        if identifier.hasPrefix(Self.preBlockPrefix) {
            return !isPreBlockEnabled || (recoveringPreBlockOptOut && !headsUp.preBlockDesiredIDs.contains(identifier))
        }
        return false
    }

    // MARK: - Queue-Confined Helpers

    private func dispatchBreakAddOnQueue(grantID: String, token: UUID, request: UNNotificationRequest) {
        headsUp.breakInFlight.insert(grantID)
        center.add(request) { [weak self] error in
            guard let self else { return }
            self.queue.async {
                if self.headsUp.breakGenerations[grantID] == nil || !self.isBreakEndingEnabled {
                    self.headsUp.breakInFlight.remove(grantID)
                    self.headsUp.breakPendingRequests.removeValue(forKey: grantID)
                    self.headsUp.breakScheduledFireDates.removeValue(forKey: grantID)
                    self.center.cancel([request.identifier])
                } else if let current = self.headsUp.breakPendingRequests[grantID], current.token != token {
                    // A newer reschedule for the same grant arrived while this `add` was in flight.
                    // Do not cancel; re-dispatch once its authorization check is ready.
                    if current.readyToDispatch {
                        self.dispatchBreakAddOnQueue(grantID: grantID, token: current.token, request: current.request)
                    } else {
                        self.headsUp.breakInFlight.remove(grantID)
                    }
                } else {
                    self.headsUp.breakInFlight.remove(grantID)
                    self.headsUp.breakPendingRequests.removeValue(forKey: grantID)
                    if error != nil, self.headsUp.breakGenerations[grantID] == token {
                        self.headsUp.breakGenerations.removeValue(forKey: grantID)
                        self.headsUp.breakScheduledFireDates.removeValue(forKey: grantID)
                    }
                }
            }
        }
    }

    private func cancelOtherBreakIdentifiersOnQueue(keeping keepIdentifier: String) {
        center.pendingIdentifiers { [weak self] ids in
            guard let self else { return }
            self.queue.async {
                let removable = ids.filter { identifier in
                    guard identifier.hasPrefix(Self.breakEndingPrefix), identifier != keepIdentifier else { return false }
                    let grantID = String(identifier.dropFirst(Self.breakEndingPrefix.count))
                    return self.headsUp.breakGenerations[grantID] == nil
                }
                if !removable.isEmpty { self.center.cancel(removable) }
            }
        }
    }

    private func cancelAllBreakWarningsOnQueue() {
        headsUp.breakGenerations.removeAll()
        headsUp.breakPendingRequests.removeAll()
        headsUp.breakScheduledFireDates.removeAll()
        center.pendingIdentifiers { [weak self] ids in
            guard let self else { return }
            self.queue.async {
                let removable = ids.filter { identifier in
                    guard identifier.hasPrefix(Self.breakEndingPrefix) else { return false }
                    let grantID = String(identifier.dropFirst(Self.breakEndingPrefix.count))
                    return self.headsUp.breakGenerations[grantID] == nil
                }
                if !removable.isEmpty { self.center.cancel(removable) }
            }
        }
    }

    private func cancelAllPreBlockWarningsOnQueue() {
        headsUp.preBlockGeneration = nil
        headsUp.preBlockDesiredIDs.removeAll()
        center.pendingIdentifiers { [weak self] ids in
            guard let self else { return }
            self.queue.async {
                let removable = ids.filter { identifier in
                    identifier.hasPrefix(Self.preBlockPrefix) && !self.headsUp.preBlockDesiredIDs.contains(identifier)
                }
                if !removable.isEmpty { self.center.cancel(removable) }
            }
        }
    }

    // MARK: - Private-Safe Request Construction

    static func makeBreakEndingRequest(slot: FlintBreakWarningSlot) -> UNNotificationRequest {
        let content = UNMutableNotificationContent()
        content.title = breakEndingTitle
        content.body = breakEndingBody
        content.sound = .default
        return UNNotificationRequest(
            identifier: slot.identifier,
            content: content,
            trigger: makeUTCCalendarTrigger(at: slot.fireDate)
        )
    }

    static func makePreBlockRequest(slot: FlintPreBlockWarningSlot) -> UNNotificationRequest {
        let content = UNMutableNotificationContent()
        content.title = preBlockTitle
        content.body = preBlockBody
        content.sound = .default
        return UNNotificationRequest(
            identifier: slot.identifier,
            content: content,
            trigger: makeUTCCalendarTrigger(at: slot.fireDate)
        )
    }

    static func makeUTCCalendarTrigger(at fireDate: Date) -> UNCalendarNotificationTrigger {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let rounded = Date(timeIntervalSince1970: ceil(fireDate.timeIntervalSince1970))
        var components = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: rounded)
        components.calendar = calendar
        components.timeZone = calendar.timeZone
        return UNCalendarNotificationTrigger(dateMatching: components, repeats: false)
    }
}
