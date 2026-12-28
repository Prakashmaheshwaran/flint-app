import Foundation

// MARK: - Voluntary Edit Delay Duration & Formatting

/// Opt-in monotonic waiting period before weakening, turning off, or deleting an inactive
/// saved rule (or reducing Edit Delay itself). Off by default.
public enum FlintEditDelayDuration: Int, Codable, CaseIterable, Equatable, Comparable, Identifiable, Sendable {
    case off = 0
    case minutes15 = 900
    case hour1 = 3_600
    case hours6 = 21_600
    case hours24 = 86_400

    public var id: Int { rawValue }
    public var seconds: TimeInterval { TimeInterval(rawValue) }
    public var isArmed: Bool { self != .off }

    /// Fail-closed fallback duration used when Edit Delay storage is corrupt or unreadable (ED-INV-4).
    public static let safetyFallback: TimeInterval = 86_400

    public static func < (lhs: Self, rhs: Self) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    public var label: String {
        switch self {
        case .off: return "Off"
        case .minutes15: return "15 min"
        case .hour1: return "1 hour"
        case .hours6: return "6 hours"
        case .hours24: return "24 hours"
        }
    }

    public var adjectiveLabel: String {
        switch self {
        case .off: return "Off"
        case .minutes15: return "15-minute"
        case .hour1: return "1-hour"
        case .hours6: return "6-hour"
        case .hours24: return "24-hour"
        }
    }

    public var spokenLabel: String {
        switch self {
        case .off: return "Off"
        case .minutes15: return "15 minutes"
        case .hour1: return "1 hour"
        case .hours6: return "6 hours"
        case .hours24: return "24 hours"
        }
    }

    public static func label(for seconds: TimeInterval) -> String {
        if let exact = Self(rawValue: Int(seconds.rounded())) { return exact.label }
        return FlintEditDelayFormatting.displayRemaining(seconds)
    }

    public static func adjectiveLabel(for seconds: TimeInterval) -> String {
        if let exact = Self(rawValue: Int(seconds.rounded())) { return exact.adjectiveLabel }
        return FlintEditDelayFormatting.displayRemaining(seconds)
    }
}

/// Pure display and VoiceOver spoken duration formatting (minute granularity for >= 60s,
/// seconds only under 60s; natural spoken copy for VoiceOver).
public enum FlintEditDelayFormatting {
    public static func displayRemaining(_ seconds: TimeInterval) -> String {
        guard seconds.isFinite else { return "24h" }
        let clamped = max(0, seconds)
        if clamped == 0 { return "0s" }
        if clamped < 60 {
            return "\(Int(ceil(clamped)))s"
        }
        let totalMinutes = Int(ceil(clamped / 60))
        let hours = totalMinutes / 60
        let minutes = totalMinutes % 60
        if hours == 0 { return "\(minutes)m" }
        if minutes == 0 { return "\(hours)h" }
        return "\(hours)h \(minutes)m"
    }

    public static func spokenRemaining(_ seconds: TimeInterval) -> String {
        guard seconds.isFinite else { return "24 hours" }
        let clamped = max(0, seconds)
        if clamped == 0 { return "less than a second" }
        if clamped < 60 {
            let secs = Int(ceil(clamped))
            return secs == 1 ? "1 second" : "\(secs) seconds"
        }
        let totalMinutes = Int(ceil(clamped / 60))
        let hours = totalMinutes / 60
        let minutes = totalMinutes % 60
        let hourText = hours == 1 ? "1 hour" : "\(hours) hours"
        let minuteText = minutes == 1 ? "1 minute" : "\(minutes) minutes"
        if hours == 0 { return minuteText }
        if minutes == 0 { return hourText }
        return "\(hourText) and \(minuteText)"
    }
}

/// Transition-only VoiceOver announcement gate (zero per-second or per-minute chatter).
public struct FlintEditDelayAnnouncementTracker: Equatable, Sendable {
    public enum Event: Equatable, Sendable {
        case started(ruleName: String, durationSeconds: TimeInterval)
        case cancelled(ruleName: String)
        case applied(ruleName: String)
        case deferredToActive(ruleName: String)
        case deleteVetoed(ruleName: String)
        case settingChanged(String)
    }

    private var lastAnnouncement: String?

    public init() {}

    public mutating func announcement(for event: Event) -> String? {
        let text: String
        switch event {
        case let .started(name, seconds):
            text = "Edit Delay started for \(name). Ready in \(FlintEditDelayFormatting.spokenRemaining(seconds))."
        case let .cancelled(name):
            text = "Pending change for \(name) cancelled."
        case let .applied(name):
            text = "Pending change for \(name) applied."
        case let .deferredToActive(name):
            text = "Pending change for \(name) is waiting for the active block to end."
        case let .deleteVetoed(name):
            text = "Deletion of \(name) is paused while an active block is running."
        case let .settingChanged(summary):
            text = summary
        }
        guard text != lastAnnouncement else { return nil }
        lastAnnouncement = text
        return text
    }

    public mutating func reset() {
        lastAnnouncement = nil
    }
}

// MARK: - Monotonic Anchor (ED-INV-1, ED-INV-2, ED-INV-3)

/// Pure monotonic countdown anchor for Voluntary Edit Delay.
/// Uses `FlintLedgerInstant.elapsed(until:)` so wall-clock jumps, timezone/DST shifts, and
/// iOS 27 `boottime:` shifts with non-decreasing monotonic time never distort remaining time,
/// while genuine reboots re-anchor the conservative remaining bound without shortening it.
public struct FlintEditDelayAnchor: Codable, Equatable, Sendable {
    public static let defaultCheckpointInterval: TimeInterval = 60

    public var duration: TimeInterval
    public var remainingSeconds: TimeInterval
    public var instant: FlintLedgerInstant
    public var reanchoredAfterReboot: Bool

    public init(
        duration: TimeInterval,
        remainingSeconds: TimeInterval? = nil,
        instant: FlintLedgerInstant,
        reanchoredAfterReboot: Bool = false
    ) {
        self.duration = duration
        self.remainingSeconds = remainingSeconds ?? duration
        self.instant = instant
        self.reanchoredAfterReboot = reanchoredAfterReboot
    }

    public var isValid: Bool {
        duration.isFinite && duration > 0 && duration <= FlintEditDelayDuration.safetyFallback
            && remainingSeconds.isFinite && remainingSeconds >= 0 && remainingSeconds <= duration
            && instant.monotonic.isFinite && instant.monotonic >= 0
            && instant.wall.timeIntervalSince1970.isFinite
    }

    /// Read-only remaining time calculation (never writes storage).
    public func remaining(at now: FlintLedgerInstant) -> TimeInterval {
        guard isValid else { return FlintEditDelayDuration.safetyFallback }
        if let elapsed = instant.elapsed(until: now) {
            return max(0, min(remainingSeconds, remainingSeconds - max(0, elapsed)))
        }
        // Real reboot: keep the last verified remaining bound (never shorten or clear).
        return max(0, min(duration, remainingSeconds))
    }

    public func isMatured(at now: FlintLedgerInstant) -> Bool {
        isValid && remaining(at: now) <= 0
    }

    /// Throttled incremental monotonic checkpoint under lock.
    /// Returns `true` when mutated and ready to persist (elapsed >= throttle, maturity reached,
    /// reboot re-anchor, or forced checkpoint). Never call from a SwiftUI view body.
    @discardableResult
    public mutating func checkpoint(
        at now: FlintLedgerInstant,
        throttleSeconds: TimeInterval = defaultCheckpointInterval,
        force: Bool = false
    ) -> Bool {
        guard isValid else { return false }
        if let elapsed = instant.elapsed(until: now) {
            let safeElapsed = max(0, elapsed)
            let nextRemaining = max(0, min(remainingSeconds, remainingSeconds - safeElapsed))
            guard force || nextRemaining == 0 || safeElapsed >= throttleSeconds else { return false }
            guard nextRemaining != remainingSeconds || instant != now else { return false }
            remainingSeconds = nextRemaining
            instant = now
            return true
        }
        // Genuine reboot (monotonic decreased or real kernel boot UUID changed):
        // re-anchor the verified remaining bound on the new boot.
        remainingSeconds = max(0, min(duration, remainingSeconds))
        instant = now
        reanchoredAfterReboot = true
        return true
    }
}

// MARK: - Pending Rule Edit Delay Payload (Separate from FlintQueuedRuleChange)

public enum FlintPendingEditDelayStatus: String, Codable, Equatable, Sendable {
    case countingDown
    case deferredToActiveOccurrence
    case readyForHostDelete
    case deleteVetoed
}

/// Dedicated pending Edit Delay payload stored on `FlintRuleProtection.pendingEditDelay`
/// and `FlintUsageCooldownRule.pendingEditDelay`, strictly isolated from `FlintQueuedRuleChange`.
public struct FlintPendingEditDelay: Codable, Equatable, Sendable {
    public var action: FlintQueuedRuleChange.Action
    public var baseRevision: Int
    public var snapshot: Data?
    public var fingerprint: String
    public var batchID: UUID?
    /// Paired `flint.sleepConfig` payload for Sleep `.delete`, committed atomically at host maturity.
    public var deferredSleepData: Data?
    public var anchor: FlintEditDelayAnchor
    public var status: FlintPendingEditDelayStatus
    /// In-memory sentinel set only when defensive decoding encounters corrupt bytes or invalid invariants.
    public var isCorrupt: Bool

    public init(
        action: FlintQueuedRuleChange.Action,
        baseRevision: Int,
        snapshot: Data?,
        fingerprint: String,
        batchID: UUID? = nil,
        deferredSleepData: Data? = nil,
        anchor: FlintEditDelayAnchor,
        status: FlintPendingEditDelayStatus = .countingDown,
        isCorrupt: Bool = false
    ) {
        self.action = action
        self.baseRevision = baseRevision
        self.snapshot = snapshot
        self.fingerprint = fingerprint
        self.batchID = batchID
        self.deferredSleepData = deferredSleepData
        self.anchor = anchor
        self.status = status
        self.isCorrupt = isCorrupt
    }

    public static let corruptSentinel = FlintPendingEditDelay(
        action: .edit,
        baseRevision: 0,
        snapshot: nil,
        fingerprint: "",
        anchor: FlintEditDelayAnchor(
            duration: FlintEditDelayDuration.safetyFallback,
            remainingSeconds: FlintEditDelayDuration.safetyFallback,
            instant: FlintLedgerInstant(wall: .distantPast, monotonic: 0, bootID: nil)
        ),
        status: .countingDown,
        isCorrupt: true
    )

    private enum CodingKeys: String, CodingKey {
        case action, baseRevision, snapshot, fingerprint, batchID, deferredSleepData, anchor, status
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        action = try c.decode(FlintQueuedRuleChange.Action.self, forKey: .action)
        baseRevision = try c.decode(Int.self, forKey: .baseRevision)
        snapshot = try c.decodeIfPresent(Data.self, forKey: .snapshot)
        fingerprint = try c.decode(String.self, forKey: .fingerprint)
        batchID = try c.decodeIfPresent(UUID.self, forKey: .batchID)
        deferredSleepData = try c.decodeIfPresent(Data.self, forKey: .deferredSleepData)
        anchor = try c.decode(FlintEditDelayAnchor.self, forKey: .anchor)
        status = try c.decodeIfPresent(FlintPendingEditDelayStatus.self, forKey: .status) ?? .countingDown
        isCorrupt = false
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(action, forKey: .action)
        try c.encode(baseRevision, forKey: .baseRevision)
        try c.encodeIfPresent(snapshot, forKey: .snapshot)
        try c.encode(fingerprint, forKey: .fingerprint)
        try c.encodeIfPresent(batchID, forKey: .batchID)
        try c.encodeIfPresent(deferredSleepData, forKey: .deferredSleepData)
        try c.encode(anchor, forKey: .anchor)
        try c.encode(status, forKey: .status)
    }

    public var isValid: Bool {
        !isCorrupt
            && anchor.isValid
            && baseRevision > 0
            && !fingerprint.isEmpty
            && (action != .delete ? snapshot != nil : true)
    }

    public var actionNoun: String {
        switch action {
        case .edit: return "Changes"
        case .turnOff: return "Turn off"
        case .delete: return "Deletion"
        }
    }

    public var actionVerb: String {
        switch action {
        case .edit: return "update"
        case .turnOff: return "turn off"
        case .delete: return "delete"
        }
    }
}

/// Snapshot payload for Usage Cooldown `.edit` pending delays.
public struct FlintUsageCooldownEditSnapshot: Codable, Equatable, Sendable {
    public var name: String
    public var selectionData: Data
    public var usageMinutes: Int
    public var cooldownMinutes: Int

    public init(name: String, selectionData: Data, usageMinutes: Int, cooldownMinutes: Int) {
        self.name = name
        self.selectionData = selectionData
        self.usageMinutes = usageMinutes
        self.cooldownMinutes = cooldownMinutes
    }

    public var hasValidBounds: Bool {
        (FlintUsageCooldownRule.minUsageMinutes...FlintUsageCooldownRule.maxUsageMinutes).contains(usageMinutes)
            && (FlintUsageCooldownRule.minCooldownMinutes...FlintUsageCooldownRule.maxCooldownMinutes).contains(cooldownMinutes)
            && !selectionData.isEmpty
    }
}

// MARK: - Edit Delay Setting Configuration & Ledger-Backed Store (ED-INV-4, ED-INV-6, ED-INV-8)

public struct FlintEditDelayPendingSetting: Codable, Equatable, Sendable {
    public var target: FlintEditDelayDuration
    public var anchor: FlintEditDelayAnchor
    public var isResetFromUnavailable: Bool

    public init(target: FlintEditDelayDuration, anchor: FlintEditDelayAnchor, isResetFromUnavailable: Bool = false) {
        self.target = target
        self.anchor = anchor
        self.isResetFromUnavailable = isResetFromUnavailable
    }

    public var isValid: Bool { anchor.isValid }
}

public struct FlintEditDelayConfig: Codable, Equatable, Sendable {
    public var duration: FlintEditDelayDuration
    public var pendingChange: FlintEditDelayPendingSetting?

    public init(duration: FlintEditDelayDuration = .off, pendingChange: FlintEditDelayPendingSetting? = nil) {
        self.duration = duration
        self.pendingChange = pendingChange
    }

    public var isValid: Bool {
        pendingChange.map(\.isValid) ?? true
    }

    public var effectiveDelaySeconds: TimeInterval? {
        duration.isArmed ? duration.seconds : nil
    }
}

public enum FlintEditDelayReadState: Equatable, Sendable {
    /// Edit Delay has never been configured on this install (default: Off).
    case absent
    /// Edit Delay configuration loaded and validated.
    case loaded(FlintEditDelayConfig)
    /// Storage is unreadable, `!ruleReadReady`, or Edit Delay JSON is corrupt — fail closed (24h).
    case unavailable

    public var requiredDelaySeconds: TimeInterval? {
        switch self {
        case .absent: return nil
        case let .loaded(config): return config.effectiveDelaySeconds
        case .unavailable: return FlintEditDelayDuration.safetyFallback
        }
    }

    public var isArmedOrUnavailable: Bool { requiredDelaySeconds != nil }

    public var duration: FlintEditDelayDuration? {
        switch self {
        case .absent: return .off
        case let .loaded(config): return config.duration
        case .unavailable: return nil
        }
    }

    public var config: FlintEditDelayConfig? {
        if case let .loaded(cfg) = self { return cfg }
        return nil
    }
}

public enum FlintEditDelaySettingOutcome: Equatable, Sendable {
    case applied(FlintEditDelayConfig)
    case queued(FlintEditDelayConfig)
    case confirmationRequired(target: FlintEditDelayDuration, current: FlintEditDelayDuration, delaySeconds: TimeInterval?)
    case interactiveOriginRequired
    case unavailable
}

/// Ledger-backed store for Voluntary Edit Delay settings.
/// Preserves the global lock order (`session transition -> FlintRuleStoreLock -> FlintSleepPair -> FlintProtectionLedger`).
public final class FlintEditDelayStore {
    /// Durable marker stored in App Group defaults once Edit Delay is ever configured, so a
    /// subsequently missing/unreadable ledger fails closed (`.unavailable`) instead of `.absent`.
    public static let configuredMarkerKey = "flint.editDelay.configured"

    private let defaultsProvider: () -> UserDefaults?
    private let ledgerProvider: () -> FlintProtectionLedger?
    private let clock: FlintClock
    private let recoveryGateOverride: ((FlintLedgerState, FlintLedgerInstant) -> FlintPassRecoveryGate)?
    private let storageWritableProvider: () -> Bool

    public init(
        defaults: @escaping () -> UserDefaults? = { .flintGroup },
        ledger: @escaping () -> FlintProtectionLedger? = { FlintProtectionLedger.appGroup() },
        clock: FlintClock = .system,
        recoveryGate: ((FlintLedgerState, FlintLedgerInstant) -> FlintPassRecoveryGate)? = nil,
        storageWritable: (() -> Bool)? = nil
    ) {
        self.defaultsProvider = defaults
        self.ledgerProvider = ledger
        self.clock = clock
        self.recoveryGateOverride = recoveryGate
        self.storageWritableProvider = storageWritable ?? {
            guard let d = defaults() else { return false }
            return d.ruleReadReady
        }
    }

    public static func hasConfiguredMarker(in defaults: UserDefaults) -> Bool {
        if defaults.usesRuleIndex {
            if let value = defaults.ruleObject(configuredMarkerKey) as? Bool { return value }
            if let num = defaults.ruleObject(configuredMarkerKey) as? NSNumber { return num.boolValue }
        }
        return defaults.bool(forKey: configuredMarkerKey)
    }

    @discardableResult
    public static func writeConfiguredMarker(in defaults: UserDefaults) -> Bool {
        if defaults.usesRuleIndex {
            return defaults.commitRuleValues([configuredMarkerKey: true])
                && hasConfiguredMarker(in: defaults)
        }
        defaults.set(true, forKey: configuredMarkerKey)
        return defaults.flintSynchronize()
    }

    /// Pure read-only evaluation of Edit Delay state (never mutates storage or ledger).
    public static func readState(
        defaults: UserDefaults?,
        ledger: FlintProtectionLedger?,
        clock: FlintClock = .system,
        checkDefaultsReadReady: Bool = true
    ) -> FlintEditDelayReadState {
        if checkDefaultsReadReady {
            guard let defaults, defaults.ruleReadReady else { return .unavailable }
        }
        let configured = defaults.map(hasConfiguredMarker(in:)) ?? false
        guard let ledger else {
            return configured ? .unavailable : .absent
        }
        switch ledger.peek() {
        case let .success(state):
            return stateFromLedger(state, clock: clock, configuredMarkerPresent: configured)
        case let .failure(.unavailable(reason)):
            if !configured && reason == "ledger is not initialized" {
                return .absent
            }
            return .unavailable
        case .failure:
            return .unavailable
        }
    }

    /// Evaluate Edit Delay state directly from an already-loaded `FlintLedgerState` (e.g. inside
    /// an existing `FlintUsageCooldownController` ledger transaction without re-entering the lock).
    public static func stateFromLedger(
        _ state: FlintLedgerState,
        clock: FlintClock = .system,
        configuredMarkerPresent: Bool = false
    ) -> FlintEditDelayReadState {
        if state.editDelayCorrupt == true {
            return .unavailable
        }
        guard var config = state.editDelay else {
            return configuredMarkerPresent ? .unavailable : .absent
        }
        guard config.isValid else {
            return .unavailable
        }
        let now = FlintLedgerInstant(clock: clock)
        if let pending = config.pendingChange, pending.anchor.isMatured(at: now) {
            config.duration = pending.target
            config.pendingChange = nil
        }
        return .loaded(config)
    }

    public func readState() -> FlintEditDelayReadState {
        Self.readState(defaults: defaultsProvider(), ledger: ledgerProvider(), clock: clock)
    }

    /// Throttled monotonic checkpointing + reboot re-anchoring + maturing pending setting changes.
    /// Inspects raw `ledger.peek()` before short-circuiting so matured setting changes always
    /// commit to disk and cannot resurrect after reboot.
    @discardableResult
    public func reconcileSetting() -> FlintEditDelayReadState {
        guard let defaults = defaultsProvider(), defaults.ruleReadReady else { return .unavailable }
        let configured = Self.hasConfiguredMarker(in: defaults)
        guard let ledger = ledgerProvider() else { return configured ? .unavailable : .absent }

        switch ledger.peek() {
        case let .success(rawState):
            if rawState.editDelayCorrupt == true { return .unavailable }
            guard let rawConfig = rawState.editDelay else {
                return configured ? .unavailable : .absent
            }
            guard rawConfig.isValid else { return .unavailable }
            guard rawConfig.pendingChange != nil else {
                return .loaded(rawConfig)
            }
        case let .failure(.unavailable(reason)):
            if !configured && reason == "ledger is not initialized" {
                return .absent
            }
            return .unavailable
        case .failure:
            return .unavailable
        }

        let now = FlintLedgerInstant(clock: clock)
        let result = ledger.transaction { state -> FlintEditDelayReadState in
            if state.editDelayCorrupt == true { return .unavailable }
            guard var config = state.editDelay else {
                return configured ? .unavailable : .absent
            }
            guard config.isValid else { return .unavailable }
            guard var pending = config.pendingChange else { return .loaded(config) }
            if pending.anchor.isMatured(at: now) {
                config.duration = pending.target
                config.pendingChange = nil
                state.editDelay = config
                return .loaded(config)
            }
            if pending.anchor.checkpoint(at: now) {
                config.pendingChange = pending
                state.editDelay = config
            }
            return .loaded(config)
        }
        return (try? result.get()) ?? .unavailable
    }

    /// Interactive request to enable, increase, shorten, or turn off Edit Delay (ED-INV-6, ED-INV-8).
    @discardableResult
    public func requestChange(
        to target: FlintEditDelayDuration,
        confirmed: Bool,
        origin: FlintRuleMutationOrigin = .interactive
    ) -> FlintEditDelaySettingOutcome {
        guard origin == .interactive else { return .interactiveOriginRequired }
        guard let defaults = defaultsProvider(), defaults.ruleReadReady, storageWritableProvider() else {
            return .unavailable
        }
        guard let ledger = ledgerProvider() else { return .unavailable }
        let configured = Self.hasConfiguredMarker(in: defaults)

        let tx = ledger.transaction { state -> FlintEditDelaySettingOutcome in
            let now = FlintLedgerInstant(clock: self.clock)
            if state.editDelayCorrupt == true || (configured && state.editDelay == nil) {
                return .unavailable
            }
            var config = state.editDelay ?? FlintEditDelayConfig(duration: .off)
            guard config.isValid else { return .unavailable }

            // Mature any already-elapsed pending setting change first.
            if let pending = config.pendingChange, pending.anchor.isMatured(at: now) {
                config.duration = pending.target
                config.pendingChange = nil
                state.editDelay = config
            }

            if target == config.duration && config.pendingChange == nil {
                return .applied(config)
            }

            // F10: Evaluate pass recovery atomically inside the ledger transaction using `self.clock`.
            // Emergency Pass recovery (.suspended) yields Edit Delay settings immediately (ED-INV-8).
            // `.unavailable` gate NEVER yields.
            let gate = self.recoveryGateOverride?(state, now) ?? FlintPassRecoveryGate.evaluate(state, at: now)
            if case .suspended = gate {
                config.duration = target
                config.pendingChange = nil
                state.editDelay = config
                return .applied(config)
            }

            // Enabling or increasing duration applies immediately after explicit confirmation.
            if target >= config.duration {
                guard confirmed else {
                    return .confirmationRequired(target: target, current: config.duration, delaySeconds: nil)
                }
                config.duration = target
                config.pendingChange = nil
                state.editDelay = config
                return .applied(config)
            }

            // Reducing duration or turning Off queues a pending setting change governed by the
            // currently active duration (ED-INV-6).
            let activeDelay = config.duration.seconds
            guard confirmed else {
                return .confirmationRequired(target: target, current: config.duration, delaySeconds: activeDelay)
            }
            let anchor = FlintEditDelayAnchor(duration: activeDelay, remainingSeconds: activeDelay, instant: now)
            config.pendingChange = FlintEditDelayPendingSetting(target: target, anchor: anchor, isResetFromUnavailable: false)
            state.editDelay = config
            return .queued(config)
        }

        guard case let .success(outcome) = tx else { return .unavailable }
        switch outcome {
        case .applied, .queued:
            _ = Self.writeConfiguredMarker(in: defaults)
        default:
            break
        }
        return outcome
    }

    /// Durable 24-hour reset flow for `.unavailable` (corrupt Edit Delay config) when storage is writable (ED-INV-4).
    /// Fails closed (`.unavailable`) when storage is genuinely unwritable or `!ruleReadReady`.
    @discardableResult
    public func startUnavailableReset(
        confirmed: Bool,
        origin: FlintRuleMutationOrigin = .interactive
    ) -> FlintEditDelaySettingOutcome {
        guard origin == .interactive else { return .interactiveOriginRequired }
        guard let defaults = defaultsProvider(), defaults.ruleReadReady, storageWritableProvider() else {
            return .unavailable
        }
        guard let ledger = ledgerProvider() else { return .unavailable }
        guard confirmed else {
            return .confirmationRequired(target: .off, current: .hours24, delaySeconds: FlintEditDelayDuration.safetyFallback)
        }

        let now = FlintLedgerInstant(clock: clock)
        let anchor = FlintEditDelayAnchor(
            duration: FlintEditDelayDuration.safetyFallback,
            remainingSeconds: FlintEditDelayDuration.safetyFallback,
            instant: now
        )
        let resetConfig = FlintEditDelayConfig(
            duration: .hours24,
            pendingChange: FlintEditDelayPendingSetting(target: .off, anchor: anchor, isResetFromUnavailable: true)
        )

        let tx = ledger.transaction { state -> FlintEditDelaySettingOutcome in
            // Quarantine corrupt Edit Delay state and persist a valid 24h -> Off reset config.
            state.editDelayCorrupt = nil
            state.editDelay = resetConfig
            return .queued(resetConfig)
        }
        guard case let .success(outcome) = tx else { return .unavailable }
        guard Self.writeConfiguredMarker(in: defaults) else { return .unavailable }
        // Verify durable readback before claiming reset started.
        guard case let .loaded(verified) = readState(), verified == resetConfig else {
            return .unavailable
        }
        return outcome
    }

    /// Immediate cancellation of any pending Edit Delay setting reduction or 24h reset (ED-INV-7).
    @discardableResult
    public func cancelPendingChange(
        origin: FlintRuleMutationOrigin = .interactive
    ) -> FlintEditDelaySettingOutcome {
        guard origin == .interactive else { return .interactiveOriginRequired }
        guard let defaults = defaultsProvider(), defaults.ruleReadReady, storageWritableProvider() else {
            return .unavailable
        }
        guard let ledger = ledgerProvider() else { return .unavailable }
        let tx = ledger.transaction { state -> FlintEditDelaySettingOutcome in
            if state.editDelayCorrupt == true { return .unavailable }
            guard var config = state.editDelay, config.isValid else { return .unavailable }
            config.pendingChange = nil
            state.editDelay = config
            return .applied(config)
        }
        guard case let .success(outcome) = tx else { return .unavailable }
        return outcome
    }
}
