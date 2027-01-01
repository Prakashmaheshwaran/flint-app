import Foundation
#if canImport(FamilyControls) && os(iOS)
import FamilyControls
#endif

enum FlintScheduleChecks {
    static let domain = "scheduleChecks"
    static let failed = "Schedule check could not be queued. Retry schedules."
    static let pending = "Schedule check pending. Flint will retry when storage is available."
    static func owns(_ failure: FlintArmingHealth.Failure) -> Bool {
        failure.activityName == "schedules" && (failure.reason == failed || failure.reason == pending)
    }
}

/// Shared App Group I/O — the only way the host app and the system extensions exchange state.
/// Stores the `Codable` `FamilyActivitySelection` (the user's opaque token picks) and the list
/// of configured sessions. Named `ManagedSettingsStore`s auto-share on iOS 16+, but the
/// selection blob and app-defined state still need this group.
public final class FlintGroupStore {
    public static let appGroupID = "group.app.flint.focus"

    private enum Key {
        static let selection = "flint.selection"
        static let sessions = "flint.sessions"
        static let activeSession = "flint.activeSession"
        static let limits = FlintRuleStoreKey.limits.rawValue
        static let appGroups = "flint.appGroups"
        static let emergencyPassLastUsed = "flint.emergencyPass.lastUsed"
        static let pinRecord = "flint.pin.record"
        static let pinLockout = "flint.pin.lockout"
        static let pinHash = "flint.pin.hash"
        static let pinSalt = "flint.pin.salt"
        static let openLimitState = "flint.openLimit.state"
        static let armingHealth = "flint.armingHealth"
    }

    let defaults: UserDefaults
    init(projectionDefaults: UserDefaults) { defaults = projectionDefaults }

    #if DEBUG
    init(fixture: UserDefaults & FlintRuleIndexFixture) { defaults = fixture }
    #endif

    /// Returns nil if the App Group is misconfigured (entitlement missing) — fail loudly in dev.
    public init?(suiteName: String = FlintGroupStore.appGroupID) {
        if suiteName == FlintGroupStore.appGroupID {
            guard let shared = UserDefaults.flintGroup else { return nil }
            defaults = shared
            return
        }
        guard let defaults = UserDefaults(suiteName: suiteName) else { return nil }
        self.defaults = defaults
    }

    // MARK: Sessions

    public func saveSessions(_ sessions: [FlintSession]) {
        defaults.set(try? JSONEncoder().encode(sessions), forKey: Key.sessions)
    }

    public func loadSessions() -> [FlintSession] {
        guard let data = defaults.data(forKey: Key.sessions) else { return [] }
        return (try? JSONDecoder().decode([FlintSession].self, from: data)) ?? []
    }

    // MARK: Active session

    public func saveActiveSession(_ session: FlintActiveSession) {
        // An encoding failure keeps the previous record instead of erasing it (ADR-012 §8).
        guard let data = try? JSONEncoder().encode(session) else { return }
        defaults.storeSessionProjection(data, key: Key.activeSession)
    }

    public func loadActiveSession() -> FlintActiveSession? {
        guard let data = defaults.ruleObject(Key.activeSession) as? Data else { return nil }
        return try? JSONDecoder().decode(FlintActiveSession.self, from: data)
    }

    /// True when anything is stored under the session key — including a record that doesn't
    /// decode or has the wrong type — so unreadable state is never mistaken for "no session"
    /// (ADR-012 §8).
    public func hasActiveSessionRecord() -> Bool {
        defaults.ruleObject(Key.activeSession) != nil
    }

    /// Whether this suite shows the protection ledger's initialization marker: evidence the shared
    /// state was actually read, not a locked or unavailable container reading as empty.
    public func isProtectionStateReadable() -> Bool {
        (try? FlintProtectionLedger.marker(in: defaults)) != nil
    }

    public func clearActiveSession() {
        defaults.storeSessionProjection(nil, key: Key.activeSession)
    }

    // MARK: Emergency pass

    @available(*, unavailable, message: "Use FlintEmergencyPassController.status(); legacy timestamps are imported by the ledger only.")
    public func emergencyPassLastUsed() -> Date? {
        let t = defaults.double(forKey: Key.emergencyPassLastUsed)
        return t > 0 ? Date(timeIntervalSince1970: t) : nil
    }

    @available(*, unavailable, message: "Use FlintEmergencyPassController.use(previewRevision:operationID:); only the ledger may consume a pass.")
    public func recordEmergencyPassUse(_ date: Date = Date()) {
        defaults.set(date.timeIntervalSince1970, forKey: Key.emergencyPassLastUsed)
    }

    // MARK: App PIN

    private func indexedRuleValue(_ key: String, in values: [String: Any]) -> Any? {
        if values[key] as? String == UserDefaults.clearedRuleMarker { return nil }
        return values[key] ?? defaults.object(forKey: key)
    }

    /// Distinguishes an absent PIN from a valid saved PIN and from unreadable, partial, or
    /// corrupt storage so `FlintAppLock` fails closed instead of silently unlocking (P1-1).
    /// On the canonical App Group suite, reads atomically from the SHA-256-verified
    /// `FlintRuleIndex` (inheriting pre-upgrade legacy keys when absent) so physical iOS 27+
    /// `synchronize()` / `CFPreferencesAppSynchronize` false negatives cannot lock users out.
    public func pinStorageState() -> FlintPINStorageState {
        let rawRecord: Any?
        let rawHash: Any?
        let rawSalt: Any?
        if defaults.usesRuleIndex {
            guard let directory = FlintSleepPair.directory(defaults),
                  let values = FlintRuleIndex.access(in: directory) else {
                return .unavailable
            }
            rawRecord = indexedRuleValue(Key.pinRecord, in: values)
            rawHash = indexedRuleValue(Key.pinHash, in: values)
            rawSalt = indexedRuleValue(Key.pinSalt, in: values)
        } else {
            guard defaults.flintSynchronize() else { return .unavailable }
            rawRecord = defaults.object(forKey: Key.pinRecord)
            rawHash = defaults.object(forKey: Key.pinHash)
            rawSalt = defaults.object(forKey: Key.pinSalt)
        }
        if let rawRecord {
            guard let data = rawRecord as? Data,
                  let record = try? JSONDecoder().decode(FlintPINRecord.self, from: data),
                  record.isValid else {
                return .unavailable
            }
            return .set(record)
        }
        if rawHash == nil && rawSalt == nil {
            return .notSet
        }
        guard let hash = rawHash as? String,
              let salt = rawSalt as? String else {
            return .unavailable
        }
        let legacy = FlintPINRecord(
            version: 1,
            algorithm: .sha256Salted,
            hash: hash,
            salt: salt,
            iterations: nil
        )
        return legacy.isValid ? .set(legacy) : .unavailable
    }

    /// Writes a single encoded PIN record and verifies read-back before removing legacy keys.
    /// A write failure leaves any previously stored PIN intact.
    @discardableResult
    public func savePINRecord(_ record: FlintPINRecord) -> Bool {
        guard record.isValid, let data = try? JSONEncoder().encode(record) else { return false }
        if defaults.usesRuleIndex {
            guard defaults.commitRuleValues([
                Key.pinRecord: data,
                Key.pinHash: UserDefaults.clearedRuleMarker,
                Key.pinSalt: UserDefaults.clearedRuleMarker
            ]) else {
                return false
            }
            guard case let .set(decoded) = pinStorageState(), decoded == record else {
                return false
            }
            defaults.removeObject(forKey: Key.pinHash)
            defaults.removeObject(forKey: Key.pinSalt)
            return true
        }
        let previous = defaults.object(forKey: Key.pinRecord)
        defaults.set(data, forKey: Key.pinRecord)
        guard defaults.flintSynchronize(),
              let stored = defaults.data(forKey: Key.pinRecord),
              stored == data,
              let decoded = try? JSONDecoder().decode(FlintPINRecord.self, from: stored),
              decoded == record else {
            if let previous {
                defaults.set(previous, forKey: Key.pinRecord)
            } else {
                defaults.removeObject(forKey: Key.pinRecord)
            }
            defaults.flintSynchronize()
            return false
        }
        defaults.removeObject(forKey: Key.pinHash)
        defaults.removeObject(forKey: Key.pinSalt)
        defaults.flintSynchronize()
        return true
    }

    public func pinRecord() -> (hash: String, salt: String)? {
        guard case let .set(record) = pinStorageState() else { return nil }
        return (record.hash, record.salt)
    }

    public func setPINRecord(hash: String, salt: String) {
        let record = FlintPINRecord(
            version: 1,
            algorithm: .sha256Salted,
            hash: hash,
            salt: salt,
            iterations: nil
        )
        _ = savePINRecord(record)
    }

    @discardableResult
    public func clearPINRecord() -> Bool {
        if defaults.usesRuleIndex {
            guard defaults.commitRuleValues([
                Key.pinRecord: UserDefaults.clearedRuleMarker,
                Key.pinHash: UserDefaults.clearedRuleMarker,
                Key.pinSalt: UserDefaults.clearedRuleMarker,
                Key.pinLockout: UserDefaults.clearedRuleMarker
            ]) else {
                return false
            }
            defaults.removeObject(forKey: Key.pinRecord)
            defaults.removeObject(forKey: Key.pinHash)
            defaults.removeObject(forKey: Key.pinSalt)
            defaults.removeObject(forKey: Key.pinLockout)
            return pinStorageState() == .notSet && pinLockoutStorageState() == .absent
        }
        defaults.removeObject(forKey: Key.pinRecord)
        defaults.removeObject(forKey: Key.pinHash)
        defaults.removeObject(forKey: Key.pinSalt)
        defaults.removeObject(forKey: Key.pinLockout)
        guard defaults.flintSynchronize() else { return false }
        return defaults.object(forKey: Key.pinRecord) == nil
            && defaults.object(forKey: Key.pinHash) == nil
            && defaults.object(forKey: Key.pinSalt) == nil
            && defaults.object(forKey: Key.pinLockout) == nil
    }

    public func pinLockoutStorageState() -> FlintPINLockoutStorageState {
        let raw: Any?
        if defaults.usesRuleIndex {
            guard let directory = FlintSleepPair.directory(defaults),
                  let values = FlintRuleIndex.access(in: directory) else {
                return .unavailable
            }
            raw = indexedRuleValue(Key.pinLockout, in: values)
        } else {
            guard defaults.flintSynchronize() else { return .unavailable }
            raw = defaults.object(forKey: Key.pinLockout)
        }
        guard let raw else { return .absent }
        guard let data = raw as? Data,
              let state = try? JSONDecoder().decode(FlintPINLockoutState.self, from: data),
              state.isValid else {
            return .unavailable
        }
        return .loaded(state)
    }

    @discardableResult
    public func savePINLockoutState(_ state: FlintPINLockoutState) -> Bool {
        guard state.isValid, let data = try? JSONEncoder().encode(state) else { return false }
        if defaults.usesRuleIndex {
            guard defaults.commitRuleValues([Key.pinLockout: data]) else { return false }
            guard case let .loaded(stored) = pinLockoutStorageState(), stored == state else {
                return false
            }
            return true
        }
        defaults.set(data, forKey: Key.pinLockout)
        guard defaults.flintSynchronize(),
              let stored = defaults.data(forKey: Key.pinLockout),
              stored == data else {
            return false
        }
        return true
    }

    @discardableResult
    public func clearPINLockoutState() -> Bool {
        if defaults.usesRuleIndex {
            guard defaults.commitRuleValues([Key.pinLockout: UserDefaults.clearedRuleMarker]) else {
                return false
            }
            defaults.removeObject(forKey: Key.pinLockout)
            return pinLockoutStorageState() == .absent
        }
        defaults.removeObject(forKey: Key.pinLockout)
        guard defaults.flintSynchronize() else { return false }
        return defaults.object(forKey: Key.pinLockout) == nil
    }

    // MARK: Open-limit counters

    @available(*, unavailable, message: "Legacy migration payload only; use FlintOpenCredit.preview/accept and the protection ledger.")
    public func loadOpenLimitState() -> FlintOpenLimitState {
        guard let data = defaults.data(forKey: Key.openLimitState) else { return FlintOpenLimitState() }
        return (try? JSONDecoder().decode(FlintOpenLimitState.self, from: data)) ?? FlintOpenLimitState()
    }

    @available(*, unavailable, message: "Live Open counters are committed only through the protection ledger.")
    public func saveOpenLimitState(_ state: FlintOpenLimitState) {
        defaults.set(try? JSONEncoder().encode(state), forKey: Key.openLimitState)
    }

    // MARK: Arming health (what DeviceActivity actually accepted)

    // Health is advisory. Its failures must neither block policy commits nor
    // resurrect a previous successful report. Keep issue identities independent
    // of the health blob so an older acknowledgement cannot erase a new issue.
    private func healthValues() -> [String: Any]? {
        guard defaults.usesRuleIndex else { return [:] }
        guard let directory = FlintSleepPair.directory(defaults) else { return nil }
        return FlintRuleIndex.snapshot(in: directory, file: .health)
    }

    @discardableResult
    private func saveHealthValues(_ values: [String: Any]) -> Bool {
        if defaults.usesRuleIndex {
            guard let directory = FlintSleepPair.directory(defaults) else { return false }
            return FlintRuleIndex.access(in: directory, file: .health, replacing: values) != nil
        }
        for (key, value) in values { defaults.set(value, forKey: key) }
        return defaults.flintSynchronize()
    }

    private static let healthFallbackLock = NSLock()

    public func saveArmingHealth(_ health: FlintArmingHealth) {
        guard let bytes = try? JSONEncoder().encode(health),
              saveHealthValues([Key.armingHealth: bytes]) else {
            FlintStorageDiagnostics.note("Arming report not saved"); return
        }
    }

    /// Atomically updates the persisted `FlintArmingHealth` blob under a single exclusive
    /// `LOCK_EX` hold on `flint-health.v1.lock` (or an in-process lock for test suites),
    /// preventing concurrent host and extension domain writes from clobbering sibling domains.
    @discardableResult
    public func updateArmingHealth(_ mutate: (inout FlintArmingHealth) -> Void) -> Bool {
        if defaults.usesRuleIndex {
            guard let directory = FlintSleepPair.directory(defaults) else {
                FlintStorageDiagnostics.note("Arming report not saved"); return false
            }
            let outcome = FlintRuleIndex.update(in: directory, file: .health) { entries in
                let raw = entries[Key.armingHealth] ?? defaults.object(forKey: Key.armingHealth)
                var health = (raw as? Data).flatMap { try? JSONDecoder().decode(FlintArmingHealth.self, from: $0) }
                    ?? FlintArmingHealth()
                let before = health
                mutate(&health)
                guard health != before else { return .unchanged }
                guard let bytes = try? JSONEncoder().encode(health) else { return .failed }
                entries[Key.armingHealth] = bytes
                return .commit
            }
            if !outcome.succeeded { FlintStorageDiagnostics.note("Arming report not saved") }
            return outcome.succeeded
        }
        Self.healthFallbackLock.lock()
        defer { Self.healthFallbackLock.unlock() }
        _ = defaults.flintSynchronize()
        let raw = defaults.object(forKey: Key.armingHealth)
        var health = (raw as? Data).flatMap { try? JSONDecoder().decode(FlintArmingHealth.self, from: $0) }
            ?? FlintArmingHealth()
        let before = health
        mutate(&health)
        guard health != before else { return true }
        guard let bytes = try? JSONEncoder().encode(health) else {
            FlintStorageDiagnostics.note("Arming report not saved"); return false
        }
        defaults.set(bytes, forKey: Key.armingHealth)
        let synced = defaults.flintSynchronize()
        if !synced { FlintStorageDiagnostics.note("Arming report not saved") }
        return synced
    }

    /// Atomically replaces or removes one domain's arming health report without clobbering
    /// concurrent updates to sibling domains.
    @discardableResult
    public func updateArmingHealthDomain(_ domain: String, with report: FlintArmingHealth.DomainReport?) -> Bool {
        updateArmingHealth { health in
            if let report {
                health.domains[domain] = report
            } else {
                health.domains.removeValue(forKey: domain)
            }
        }
    }

    public func loadArmingHealth() -> FlintArmingHealth {
        let values = healthValues()
        guard let values else {
            return .init(domains: [FlintScheduleChecks.domain: .init(attempted: 0, failures: [
                .init(activityName: "schedules", reason: FlintScheduleChecks.failed)
            ])])
        }
        let raw = values[Key.armingHealth] ?? defaults.object(forKey: Key.armingHealth)
        let stored = (raw as? Data).flatMap { try? JSONDecoder().decode(FlintArmingHealth.self, from: $0) }
        var health = stored ?? FlintArmingHealth()
        let domain = FlintScheduleChecks.domain
        var report = health.domains[domain] ?? .init(attempted: 0, failures: [], updatedAt: .distantPast)
        for (key, reason) in Self.checkKeys {
            let issue = values[key] ?? defaults.object(forKey: key)
            let failure = FlintArmingHealth.Failure(activityName: "schedules", reason: reason)
            guard issue != nil || report.failures.contains(failure) else { continue }
            let version = issue == nil ? Self.legacyVersion(report) : issue as? String
            report.failures.removeAll { $0 == failure }
            let resolved = values[key + ".resolved"] ?? defaults.object(forKey: key + ".resolved")
            if stored == nil || version == nil || (resolved as? String) != version {
                report.failures.append(failure)
            }
            health.domains[domain] = report
        }
        if raw != nil && stored == nil {
            health.domains[domain] = .init(attempted: 0, failures: [
                .init(activityName: "schedules", reason: FlintScheduleChecks.failed)
            ])
        }
        return health
    }

    // Each producer writes one new identity, never a load/modify/save of the
    // shared health blob. Acknowledging an older identity cannot hide a later
    // failure, even when storage pressure prevents acquiring the directory lease.
    private static let checkKeys = [
        "flint.scheduleChecks.failed": FlintScheduleChecks.failed,
        "flint.scheduleChecks.pending": FlintScheduleChecks.pending
    ]

    private static func legacyVersion(_ report: FlintArmingHealth.DomainReport) -> String {
        "legacy-\(report.updatedAt.timeIntervalSinceReferenceDate.bitPattern)"
    }

    func reportScheduleCheck(queued: Bool) {
        let key = queued ? "flint.scheduleChecks.pending" : "flint.scheduleChecks.failed"
        if !saveHealthValues([key: UUID().uuidString]) { FlintStorageDiagnostics.note("Schedule warning write failed") }
    }

    func scheduleCheckVersions() -> [String: String]? {
        guard defaults.ruleReadReady, let values = healthValues(),
              let data = (values[Key.armingHealth] ?? defaults.object(forKey: Key.armingHealth)) as? Data,
              let health = try? JSONDecoder().decode(FlintArmingHealth.self, from: data) else { return nil }
        var versions: [String: String] = [:]
        for (key, reason) in Self.checkKeys {
            if let value = values[key] ?? defaults.object(forKey: key) {
                guard let id = value as? String, UUID(uuidString: id) != nil else { return nil }
                versions[key] = id
            } else if let report = health.domains[FlintScheduleChecks.domain],
                      report.failures.contains(.init(activityName: "schedules", reason: reason)) {
                versions[key] = Self.legacyVersion(report)
            }
        }
        return versions
    }

    func resolveScheduleChecks(_ versions: [String: String]) -> Bool {
        guard !versions.isEmpty, scheduleCheckVersions() == versions else { return false }
        let resolved = Dictionary(uniqueKeysWithValues: versions.map { ($0.key + ".resolved", $0.value) })
        return saveHealthValues(resolved) && scheduleCheckVersions() == versions
    }

    // MARK: Selection (opaque tokens)

    #if canImport(FamilyControls) && os(iOS)
    public func saveSelection(_ selection: FamilyActivitySelection) {
        defaults.set(try? JSONEncoder().encode(selection), forKey: Key.selection)
    }

    public func loadSelection() -> FamilyActivitySelection? {
        guard let data = defaults.data(forKey: Key.selection) else { return nil }
        return try? JSONDecoder().decode(FamilyActivitySelection.self, from: data)
    }

    // MARK: Scheduled rules

    public static var scheduleStorageReady: Bool {
        scheduleStorageReady(in: .flintGroup)
    }

    static func scheduleStorageReady(in defaults: UserDefaults?, timeout: TimeInterval = 0.1) -> Bool {
        FlintSleepPair.ready(defaults, timeout: timeout)
    }

    @discardableResult
    public func saveRules(_ rules: [FlintScheduleRule]) -> Bool {
        // Live policy must go through the arbiter, including whole-array replacement.
        guard defaults !== UserDefaults.flintGroup else { return false }
        guard let data = try? JSONEncoder().encode(rules) else { return false }
        return FlintSleepPair.access(defaults) {
            FlintSleepPair.commit(rules: data, in: defaults)
        } == true
    }

    public func loadRules() -> [FlintScheduleRule]? {
        FlintDesiredRules.load(FlintScheduleRule.self, key: .schedules, from: defaults, migrating: false)
    }

    // MARK: Time limits

    @discardableResult
    public func saveLimits(_ limits: [FlintLimitRule]) -> Bool {
        guard defaults !== UserDefaults.flintGroup else { return false }
        if defaults.usesRuleIndex { return FlintDesiredRules.save(limits, key: .limits, to: defaults) }
        guard let data = try? JSONEncoder().encode(limits) else { return false }
        defaults.set(data, forKey: Key.limits)
        return true
    }

    public func loadLimits() -> [FlintLimitRule] {
        guard let data = defaults.ruleObject(Key.limits) as? Data else { return [] }
        return (try? JSONDecoder().decode([FlintLimitRule].self, from: data)) ?? []
    }

    public func limitsIfAvailable() -> [FlintLimitRule]? {
        FlintDesiredRules.load(FlintLimitRule.self, key: .limits, from: defaults, migrating: false)
    }

    public func openLimitsIfAvailable() -> [FlintOpenLimitRule]? {
        FlintDesiredRules.load(FlintOpenLimitRule.self, key: .openLimits, from: defaults, migrating: false)
    }

    // MARK: Saved app groups (presets)

    public func saveAppGroups(_ groups: [FlintAppGroup]) {
        // Legacy convenience API may add/update presets, never delete by omission.
        func save() {
            guard let current = loadAppGroupsIfAvailable(), current.allSatisfy({ old in
                groups.contains { $0.id == old.id && $0.revision == old.revision }
            }) else { return }
            _ = saveVerified(groups)
        }
        #if canImport(DeviceActivity) && canImport(ManagedSettings)
        if defaults === UserDefaults.flintGroup {
            _ = FlintRuleStoreLock.withLock(environment: .live, save)
            return
        }
        #endif
        save()
    }

    func saveVerified(_ groups: [FlintAppGroup]) -> Bool {
        guard Set(groups.map(\.id)).count == groups.count, groups.allSatisfy({ !$0.id.isEmpty }),
              let data = try? JSONEncoder().encode(groups) else { return false }
        if defaults.usesRuleIndex {
            return defaults.commitRuleValues([Key.appGroups: data]) && loadAppGroupsIfAvailable() == groups
        }
        let before = defaults.object(forKey: Key.appGroups)
        defaults.set(data, forKey: Key.appGroups)
        guard defaults.flintSynchronize(), loadAppGroupsIfAvailable() == groups else {
            defaults.set(before, forKey: Key.appGroups)
            defaults.flintSynchronize()
            return false
        }
        return true
    }

    public func loadAppGroupsIfAvailable() -> [FlintAppGroup]? {
        guard defaults.ruleReadReady else { return nil }
        if !defaults.usesRuleIndex, !defaults.flintSynchronize() { return nil }
        guard let raw = defaults.ruleObject(Key.appGroups) else { return [] }
        guard let data = raw as? Data, let groups = try? JSONDecoder().decode([FlintAppGroup].self, from: data),
              Set(groups.map(\.id)).count == groups.count, groups.allSatisfy({ !$0.id.isEmpty }) else { return nil }
        return groups
    }

    public func loadAppGroups() -> [FlintAppGroup] {
        Self.loadAppGroups(from: defaults)
    }

    static func loadAppGroups(from defaults: UserDefaults) -> [FlintAppGroup] {
        FlintGroupStore(projectionDefaults: defaults).loadAppGroupsIfAvailable() ?? []
    }
    #endif
}
