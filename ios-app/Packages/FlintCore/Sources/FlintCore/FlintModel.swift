import Foundation

/// How hard it is to break/stop a block early. `hardcore` (Deep Focus) is paywalled in Opal;
/// in Flint it is FREE — the whole point. Enforced in app-state logic on top of the OS shield.
public enum BreakLevel: String, Codable, CaseIterable, Sendable {
    case easy
    case harder
    case hardcore
}

/// A recurring schedule window. `daysOfWeek` uses `Calendar` weekday numbering (1 = Sunday …
/// 7 = Saturday); empty means every day. Maps onto a repeating `DeviceActivitySchedule`.
public struct FlintSchedule: Codable, Equatable, Sendable {
    public var daysOfWeek: Set<Int>
    public var startHour: Int
    public var startMinute: Int
    public var endHour: Int
    public var endMinute: Int

    public init(
        daysOfWeek: Set<Int> = [],
        startHour: Int,
        startMinute: Int = 0,
        endHour: Int,
        endMinute: Int = 0
    ) {
        self.daysOfWeek = daysOfWeek
        self.startHour = startHour
        self.startMinute = startMinute
        self.endHour = endHour
        self.endMinute = endMinute
    }
}

/// A configured block. `schedule == nil` means a manual "Block Now" session. Flint imposes no
/// product/paywall count cap or 24h-advance cap, but iOS has a finite, undocumented
/// `DeviceActivity` registration pool shared by Flint's monitors. The selected app/site tokens
/// are stored separately in the App Group (see `FlintGroupStore`) because tokens are opaque.
public struct FlintSession: Codable, Identifiable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var breakLevel: BreakLevel
    public var schedule: FlintSchedule?
    /// Allow-list ("brick phone") mode: shield everything except the allowed tokens.
    public var allowListMode: Bool
    public var enabled: Bool

    public init(
        id: String = UUID().uuidString,
        name: String,
        breakLevel: BreakLevel = .easy,
        schedule: FlintSchedule? = nil,
        allowListMode: Bool = false,
        enabled: Bool = true
    ) {
        self.id = id
        self.name = name
        self.breakLevel = breakLevel
        self.schedule = schedule
        self.allowListMode = allowListMode
        self.enabled = enabled
    }
}

// MARK: - Wave-1 vertical scaffolding (shared stubs)
//
// The types below are the cross-cutting model shapes the Wave-1 iOS verticals build on. They live
// here in FlintCore — not in each vertical's `Flint/Features/<X>` folder — because their
// enforcement crosses the app↔extension boundary: the host app writes them, but the system
// extensions (which cannot import the app target) must read them to keep enforcing while the app is
// closed. Each is pure Foundation + Codable to match the rest of FlintCore and stay testable.
//
// Ownership: web-restriction (I-PRIVACY → FlintWebRestrictions.swift) and open-limit
// (I-OPENLIMITS → FlintOpenLimit.swift) types live in those verticals' own FlintCore files, so
// they are intentionally NOT defined here (same module = duplicate symbols otherwise).

/// A Pomodoro cycle: a focus interval, a break interval, and how many rounds to run. Referenced by
/// the "Start Pomodoro" App Intent (I-SHORTCUTS) and Block-Now's Pomodoro mode. Pure data — the
/// controller turns the whole chain into one timed `FlintActiveSession` with a frozen
/// `FlintPomodoroPlan` (F01). The optional long-rest fields are additive: records saved before
/// them decode with no long rest.
public struct FlintPomodoroConfig: Codable, Equatable, Sendable {
    public var focusMinutes: Int
    public var breakMinutes: Int
    public var rounds: Int
    /// Optional longer rest, every `longRestEvery` rounds (both set, or neither).
    public var longRestMinutes: Int?
    public var longRestEvery: Int?

    public init(focusMinutes: Int = 25, breakMinutes: Int = 5, rounds: Int = 4,
                longRestMinutes: Int? = nil, longRestEvery: Int? = nil) {
        self.focusMinutes = focusMinutes
        self.breakMinutes = breakMinutes
        self.rounds = rounds
        self.longRestMinutes = longRestMinutes
        self.longRestEvery = longRestEvery
    }

    /// The classic 25 / 5 × 4 cycle.
    public static let standard = FlintPomodoroConfig()

    /// Whole-cycle wall-clock minutes (focus rounds + the breaks between them).
    /// Invalid intervals return zero. An unrepresentable positive duration saturates
    /// so an oversized cycle cannot look like a short one.
    public var totalMinutes: Int {
        guard rounds > 0, focusMinutes >= 0, breakMinutes >= 0,
              (longRestMinutes ?? 0) >= 0, (longRestEvery ?? 0) >= 0 else { return 0 }
        let rests = rounds - 1
        let extended: Int
        if let every = longRestEvery, every > 0, longRestMinutes != nil {
            extended = rests / every
        } else {
            extended = 0
        }
        let focus = rounds.multipliedReportingOverflow(by: focusMinutes)
        let regular = (rests - extended).multipliedReportingOverflow(by: breakMinutes)
        let longer = extended.multipliedReportingOverflow(by: longRestMinutes ?? 0)
        guard !focus.overflow, !regular.overflow, !longer.overflow else { return .max }
        let subtotal = focus.partialValue.addingReportingOverflow(regular.partialValue)
        guard !subtotal.overflow else { return .max }
        let total = subtotal.partialValue.addingReportingOverflow(longer.partialValue)
        return total.overflow ? .max : total.partialValue
    }
}

/// A portable description of a session to start, so an App Intent (Shortcuts / Siri, I-SHORTCUTS)
/// or a Focus Filter (I-FOCUSFILTER) can ask the app to begin a block without holding opaque
/// FamilyControls tokens itself. Resolve `appGroupID` against the saved `FlintAppGroup`s
/// (`FlintGroupStore.loadAppGroups()`); a nil id means "use the current/last selection".
public struct FlintSessionRequest: Codable, Equatable, Sendable {
    /// Saved app-group/preset to block. nil = the current/last selection.
    public var appGroupID: String?
    /// Run length in minutes; <= 0 means open-ended (until manually stopped).
    public var durationMinutes: Int
    public var breakLevel: BreakLevel
    /// Allow-list ("brick phone") mode: shield everything except the selection.
    public var allowListMode: Bool
    public var name: String

    public init(
        appGroupID: String? = nil,
        durationMinutes: Int = 0,
        breakLevel: BreakLevel = .easy,
        allowListMode: Bool = false,
        name: String = "Focus"
    ) {
        self.appGroupID = appGroupID
        self.durationMinutes = durationMinutes
        self.breakLevel = breakLevel
        self.allowListMode = allowListMode
        self.name = name
    }

    /// Duration as a `TimeInterval` for `FlintSessionController.startBlockNow(...)` (0 = open-ended).
    public var duration: TimeInterval { max(0, TimeInterval(durationMinutes) * 60) }
}

/// Persisted settings for Flint's iOS **Focus Filter** (`SetFocusFilterIntent`, I-FOCUSFILTER):
/// when a system Focus (Work / Sleep / …) turns ON, Flint starts the block this describes; OFF
/// stops it. One-directional by design — ending the Focus ends the block, but stopping the block
/// in-app does not turn the Focus off.
public struct FlintFocusFilterConfig: Codable, Equatable, Sendable {
    public var appGroupID: String?
    public var breakLevel: BreakLevel
    public var allowListMode: Bool
    /// How long a Harder/Hardcore Focus block lasts; 0 = while the Focus is on, which only Easy
    /// may use (ADR-012 §1). Decoded with a default so older saved defaults keep loading.
    public var durationMinutes: Int

    public init(appGroupID: String? = nil, breakLevel: BreakLevel = .easy, allowListMode: Bool = false,
                durationMinutes: Int = 0) {
        self.appGroupID = appGroupID
        self.breakLevel = breakLevel
        self.allowListMode = allowListMode
        self.durationMinutes = durationMinutes
    }

    private enum CodingKeys: String, CodingKey { case appGroupID, breakLevel, allowListMode, durationMinutes }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        appGroupID = try values.decodeIfPresent(String.self, forKey: .appGroupID)
        breakLevel = try values.decode(BreakLevel.self, forKey: .breakLevel)
        allowListMode = try values.decodeIfPresent(Bool.self, forKey: .allowListMode) ?? false
        durationMinutes = try values.decodeIfPresent(Int.self, forKey: .durationMinutes) ?? 0
    }

    /// The session this filter starts while its Focus is active.
    public var sessionRequest: FlintSessionRequest {
        FlintSessionRequest(
            appGroupID: appGroupID,
            durationMinutes: durationMinutes,
            breakLevel: breakLevel,
            allowListMode: allowListMode,
            name: "Focus Filter"
        )
    }
}

/// Bedtime wind-down strictness (Opal's "Sleep Assist" tiers — all FREE in Flint).
public enum FlintSleepAssistLevel: String, Codable, CaseIterable, Sendable {
    case off          // no bedtime block
    case windDown     // harder app access; the user keeps control
    case fullAssist   // block everything except the allow-list; early exit only via Emergency Pass
}

/// Post-wake strictness (Opal's "Morning Assist" tiers — all FREE in Flint).
public enum FlintMorningAssistLevel: String, Codable, CaseIterable, Sendable {
    case off
    case slowUplift   // gentle reminders if the phone is used soon after waking
    case fullAssist   // block all non-allow-listed apps for a window after waking
}

/// **Sleep Mode + Morning Assist** — a bedtime/wake downtime engine separate from Sessions and
/// Limits (I-SLEEP). The window drives a `DeviceActivitySchedule`; Full Assist shields everything
/// except `allowGroupID`'s selection. The explicit rule tier governs editing and early exits;
/// an available Emergency Pass is a separate recovery option. Soundscapes are out of scope for
/// v1 (content, not a blocking control).
public struct FlintSleepConfig: Codable, Equatable, Sendable {
    public var enabled: Bool
    /// Bedtime → wake window. `daysOfWeek` empty = every night. Reuses `FlintSchedule`.
    public var schedule: FlintSchedule
    public var sleepAssist: FlintSleepAssistLevel
    public var morningAssist: FlintMorningAssistLevel
    /// Saved app-group whose selection stays allowed during Full Assist (nil = allow nothing).
    public var allowGroupID: String?
    /// How long Morning Full Assist keeps blocking after wake, in minutes.
    public var morningAssistMinutes: Int
    public var nightBreakLevel: BreakLevel?
    public var morningBreakLevel: BreakLevel?
    public var revision: Int? {
        willSet {
            // A decoded draft starts at its stored revision. Preserve that
            // expectation even if a caller edits the public revision field.
            if draftOrigin == nil { draftOrigin = .stored(revision) }
        }
    }
    public var contractVersion: Int?

    // In-memory only. Synthesized decoding leaves the override nil, including
    // for legacy records with no revision. A new draft explicitly expects absence.
    enum Origin: Equatable, Sendable { case absent, stored(Int?) }
    private var draftOrigin: Origin?
    var origin: Origin { draftOrigin ?? .stored(revision) }
    private enum CodingKeys: String, CodingKey {
        case enabled, schedule, sleepAssist, morningAssist, allowGroupID, morningAssistMinutes
        case nightBreakLevel, morningBreakLevel, revision, contractVersion
    }

    /// Value equality follows the wire format. Only the mutation gate compares origins.
    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.enabled == rhs.enabled && lhs.schedule == rhs.schedule
            && lhs.sleepAssist == rhs.sleepAssist && lhs.morningAssist == rhs.morningAssist
            && lhs.allowGroupID == rhs.allowGroupID && lhs.morningAssistMinutes == rhs.morningAssistMinutes
            && lhs.nightBreakLevel == rhs.nightBreakLevel && lhs.morningBreakLevel == rhs.morningBreakLevel
            && lhs.revision == rhs.revision && lhs.contractVersion == rhs.contractVersion
    }

    mutating func prepareForPublication(revision: Int) {
        self.revision = revision
        contractVersion = 12
        draftOrigin = nil
    }

    public init(
        enabled: Bool = false,
        schedule: FlintSchedule = FlintSchedule(startHour: 22, startMinute: 0, endHour: 7, endMinute: 0),
        sleepAssist: FlintSleepAssistLevel = .off,
        morningAssist: FlintMorningAssistLevel = .off,
        allowGroupID: String? = nil,
        morningAssistMinutes: Int = 60,
        nightBreakLevel: BreakLevel? = nil,
        morningBreakLevel: BreakLevel? = nil,
        revision: Int? = 1,
        contractVersion: Int? = 12
    ) {
        self.enabled = enabled
        self.schedule = schedule
        self.sleepAssist = sleepAssist
        self.morningAssist = morningAssist
        self.allowGroupID = allowGroupID
        self.morningAssistMinutes = morningAssistMinutes
        self.nightBreakLevel = nightBreakLevel
        self.morningBreakLevel = morningBreakLevel
        self.revision = revision
        self.contractVersion = contractVersion
        draftOrigin = .absent
    }

    /// Sensible starting point: 10pm–7am every night, both assists off until the user opts in.
    public static let `default` = FlintSleepConfig()
}

// MARK: - App Group persistence for the stubs
//
// `FlintGroupStore` is the canonical App Group I/O, but it's a shared/locked file in the parallel
// build, so these helpers persist the new stubs into the SAME `group.app.flint.focus` suite
// with the same JSON encoding — the host app and the system extensions read identical bytes without
// anyone editing `FlintGroupStore`. Keys stay namespaced under "flint.*" to match its convention.

extension UserDefaults {
    // A failed first lookup is not a permanent denial. Pin only a successful
    // instance: pair ownership and the confirmed-flush exception compare identity.
    final class FlintSuite {
        private let lock = NSLock()
        private var stored: UserDefaults?
        func resolve(_ make: () -> UserDefaults?) -> UserDefaults? {
            lock.lock()
            let existing = stored
            lock.unlock()
            if let existing { return existing }
            let candidate = make()
            lock.lock(); defer { lock.unlock() }
            if stored == nil { stored = candidate }
            return stored
        }
    }
    private static let flintGroupDefaults = FlintSuite()

    /// Flint's shared App Group defaults (nil if the App Group entitlement is missing).
    public static var flintGroup: UserDefaults? {
        let value = flintGroupDefaults.resolve { UserDefaults(suiteName: FlintGroupStore.appGroupID) }
        if value == nil { FlintStorageDiagnostics.note("Shared preferences unavailable") }
        return value
    }

    /// The iOS release whose deprecated `synchronize()` reports a false failure.
    static let flintFalseFlushMajorVersion = 27

    /// iOS 27 returns false from the deprecated `synchronize()` even after a successful App
    /// Group write, which previously made every rule, web, removal-guard and pass store report
    /// "unavailable". That false negative must not become a blanket `return true`, because those
    /// stores are security-sensitive and their fail-closed read-back checks are the only thing
    /// catching a genuinely unavailable container.
    @discardableResult
    func flintSynchronize() -> Bool {
        let confirmed = Self.flintSynchronizeDecision(
            flush: synchronize(),
            osMajorVersion: ProcessInfo.processInfo.operatingSystemVersion.majorVersion,
            isAppGroupInstance: Self.flintGroup.map { $0 === self } == true,
            containerAvailable: FlintGroupStore.container != nil,
            appGroupFlush: { CFPreferencesAppSynchronize(FlintGroupStore.appGroupID as CFString) })
        if !confirmed { FlintStorageDiagnostics.note("Shared preferences flush unconfirmed") }
        return confirmed
    }

    /// The whole exemption rule as a pure decision, so every branch is testable without forcing
    /// a real App Group flush to fail. A reported success always wins, so healthy hosts and older
    /// releases are untouched. Only a *false* flush, on the release that misreports it, may be
    /// overridden; only for the App Group instance itself; and only when the container exists and
    /// cfprefsd confirms the domain was flushed. Everything else keeps the failure, so a full disk
    /// or missing entitlement still surfaces instead of being masked.
    static func flintSynchronizeDecision(
        flush: Bool,
        osMajorVersion: Int,
        isAppGroupInstance: @autoclosure () -> Bool,
        containerAvailable: @autoclosure () -> Bool = true,
        appGroupFlush: () -> Bool
    ) -> Bool {
        if flush { return true }
        guard osMajorVersion >= flintFalseFlushMajorVersion else { return false }
        guard isAppGroupInstance(), containerAvailable() else { return false }
        return appGroupFlush()
    }
}

extension FlintGroupStore {
    // Use the system-issued URL for every target. A temporary lookup failure
    // must not pin nil or redirect a lock to an app-private fallback.
    static var container: URL? {
        let url = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroupID)
        if url == nil { FlintStorageDiagnostics.note("Shared container lookup failed") }
        return url
    }
}

private enum FlintStubStoreKey {
    static let sleepConfig = "flint.sleepConfig"
    static let focusFilter = "flint.focusFilterConfig"
    static let pomodoro = "flint.pomodoroConfig"
}

extension FlintSleepConfig {
    public static func load(from defaults: UserDefaults? = .flintGroup) -> FlintSleepConfig? {
        guard let defaults else { return nil }
        return FlintSleepPair.access(defaults) {
            guard let data = FlintSleepPair.object(FlintStubStoreKey.sleepConfig, in: defaults) as? Data,
                  let config = try? JSONDecoder().decode(Self.self, from: data),
                  (config.contractVersion == nil && config.revision == nil)
                    || (config.contractVersion == 12 && (config.revision ?? 0) > 0) else { return nil }
            return config
        } ?? nil
    }

    @discardableResult
    public func save(to defaults: UserDefaults? = .flintGroup,
                     confirmation: FlintRuleConfirmation? = nil) -> FlintRuleMutationResult {
        #if canImport(FamilyControls) && canImport(DeviceActivity) && canImport(ManagedSettings)
        return FlintSleepRulesController(defaults: defaults).save(self, confirmation: confirmation)
        #else
        return .unavailable
        #endif
    }
}

extension FlintFocusFilterConfig {
    public static func load(from defaults: UserDefaults? = .flintGroup) -> FlintFocusFilterConfig {
        guard let data = defaults?.data(forKey: FlintStubStoreKey.focusFilter),
              let config = try? JSONDecoder().decode(FlintFocusFilterConfig.self, from: data) else {
            return FlintFocusFilterConfig()
        }
        return config
    }

    public func save(to defaults: UserDefaults? = .flintGroup) {
        guard let defaults, let data = try? JSONEncoder().encode(self) else { return }
        #if canImport(FamilyControls) && canImport(DeviceActivity) && canImport(ManagedSettings)
        if defaults === UserDefaults.flintGroup {
            _ = FlintRuleStoreLock.withLock(environment: .live) {
                if let appGroupID {
                    guard FlintGroupStore(projectionDefaults: defaults).loadAppGroupsIfAvailable()?
                        .contains(where: { $0.id == appGroupID }) == true else { return }
                }
                defaults.set(data, forKey: FlintStubStoreKey.focusFilter)
                defaults.flintSynchronize()
            }
            return
        }
        #endif
        defaults.set(data, forKey: FlintStubStoreKey.focusFilter)
    }
}

extension FlintPomodoroConfig {
    public static func load(from defaults: UserDefaults? = .flintGroup) -> FlintPomodoroConfig {
        guard let data = defaults?.data(forKey: FlintStubStoreKey.pomodoro),
              let config = try? JSONDecoder().decode(FlintPomodoroConfig.self, from: data) else { return .standard }
        return config
    }

    public func save(to defaults: UserDefaults? = .flintGroup) {
        defaults?.set(try? JSONEncoder().encode(self), forKey: FlintStubStoreKey.pomodoro)
    }
}
