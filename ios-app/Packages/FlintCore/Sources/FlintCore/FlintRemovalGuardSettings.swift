import Foundation
#if canImport(FamilyControls) && canImport(ManagedSettings) && canImport(DeviceActivity)

/// Lightweight cross-process lock dedicated solely to removal-guard preference consent reads
/// and writes. Keeping this separate from `FlintSessionTransitionLock` prevents session
/// transition contention from silently dropping `removalGuard` / `allFiniteGuard` captures on
/// independent strict-rule starts (Usage Cooldowns, Delayed Blocks, Instagram Preset).
///
/// Lock order is strictly acyclic: session -> rule -> consent -> ledger.
final class FlintRemovalGuardConsentLock {
    private static let processLock = NSRecursiveLock()
    private static var depth = 0
    static let defaultTimeout: TimeInterval = 6

    private let url: URL?
    private let timeout: TimeInterval

    init(directory: URL?, timeout: TimeInterval = FlintRemovalGuardConsentLock.defaultTimeout) {
        self.url = directory?.appendingPathComponent("removal-guard-consent.lock")
        self.timeout = timeout
    }

    static func appGroup(timeout: TimeInterval = defaultTimeout) -> FlintRemovalGuardConsentLock {
        let dir = FlintGroupStore.container?.appendingPathComponent("FlintLedger", isDirectory: true)
        return FlintRemovalGuardConsentLock(directory: dir, timeout: timeout)
    }

    func withLock<T>(_ body: () -> T) -> T? {
        Self.processLock.lock(); defer { Self.processLock.unlock() }
        if Self.depth > 0 {
            Self.depth += 1; defer { Self.depth -= 1 }
            return body()
        }
        var fd: Int32 = -1
        if let url {
            do { try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true) }
            catch { FlintStorageDiagnostics.note("Consent lock directory", error: error); return nil }
            fd = FlintStorageLock.openFile(url, stage: "Consent lock open")
            guard fd >= 0 else { return nil }
            let deadline = ProcessInfo.processInfo.systemUptime + timeout
            while flock(fd, LOCK_EX | LOCK_NB) != 0 {
                let code = errno
                guard code == EWOULDBLOCK || code == EINTR,
                      ProcessInfo.processInfo.systemUptime < deadline else {
                    FlintStorageDiagnostics.note("Consent lock acquire", code)
                    close(fd)
                    return nil
                }
                usleep(10_000)
            }
        }
        defer {
            if fd >= 0 {
                flock(fd, LOCK_UN)
                close(fd)
            }
        }
        Self.depth += 1; defer { Self.depth -= 1 }
        return body()
    }
}

/// Preference decisions share the exact authority and inventory used by enforcement.
public struct FlintRemovalGuardSettings {
    public static let disclosure = "Flint will ask Screen Time to block deleting any app on this iPhone, including Flint, while a strict block is active. This covers Hardcore focus sessions, schedules, Sleep, and limits, plus Instagram Preset, Delayed Blocks, and Usage Cooldowns. Turning this off waits until active strict blocks end. Using an available Emergency Pass releases it, and you can revoke Flint’s access in iOS Settings → Screen Time at any time. Results vary by iOS version."

    public static let allFiniteDisclosure = "Flint will ask Screen Time to block deleting any app on this iPhone, including Flint, during any timed block—including Easy, Harder, and Hardcore focus sessions, schedules, Sleep, limits, Instagram Preset, Delayed Blocks (from the start of grace), and Usage Cooldowns. Open-ended Easy focus without an end time is excluded. Turning this off waits until active blocks end. Using an available Emergency Pass releases it, and you can revoke Flint’s access in iOS Settings → Screen Time at any time. Results vary by iOS version."

    struct CaptureConsent: Equatable, Sendable {
        var hardcore: Bool = false
        var hardcoreGeneration: UUID? = nil
        var hardcoreDisclosedAt: Date? = nil
        var finite: UUID? = nil
        var finiteDisclosedAt: Date? = nil

        static let none = CaptureConsent()
    }

    public struct DualStatus: Equatable, Sendable {
        public var hardcore: Status = .init()
        public var allFinite: Status = .init()
        public var effectiveLabel: String = "Off"
        public var effectiveActiveUntil: Date? = nil
        public var isAuthorized: Bool = true
        public var isUnavailable: Bool = false
        public init() {}
    }

    public struct Status: Equatable, Sendable {
        public var pendingOffUntil: Date? = nil
        public init() {}
        public var enabled = false
        public var label = "Off"
        public var pendingOff = false
        public var unavailable = false
    }
    public enum Change: Equatable { case saved, deferred(until: Date), unavailable, disclosureRequired }
    private let environment: FlintRemovalGuardReconciler.Environment
    public init() { environment = .live }
    init(environment: FlintRemovalGuardReconciler.Environment) { self.environment = environment }

    /// Called only at serialized acceptance. Unreadable intent is off for NEW captures.
    static func capture(defaults: UserDefaults? = .flintGroup) -> Bool {
        guard let defaults else { return false }
        return FlintRemovalGuardPreference.Store(defaults: defaults).load().captureForNewCommitment
    }

    // A finalized off rotates this generation. Older Hardcore captures have no
    // generation and remain valid until the first explicit off completes.
    static func hardcoreGeneration(_ defaults: UserDefaults?) -> UUID? {
        guard let defaults, case let .value(value, _) = FlintRemovalGuardPreference.Store(defaults: defaults).load() else { return nil }
        return value.consentID
    }

    static func captureFinite(defaults: UserDefaults? = .flintGroup, start: Date? = nil) -> UUID? {
        guard let defaults else { return nil }
        let read = FlintRemovalGuardPreference.Store(defaults: defaults, key: FlintRemovalGuardPreference.allActiveBlocksKey).load()
        guard read.captureForNewCommitment, case let .value(value, _) = read,
              let disclosed = value.disclosedAt, start.map({ disclosed <= $0 }) ?? true else { return nil }
        return value.consentID
    }

    // Serialize independent strict-rule starts with the preference writer via the dedicated
    // consent lock (never contending on `FlintSessionTransitionLock`), without invoking pass
    // preparation from monitor callbacks. Contention on the consent lock itself must still
    // commit the underlying event without inferring consent.
    static func withConsent<T>(
        defaults: UserDefaults?,
        lockDirectory: URL? = nil,
        timeout: TimeInterval = FlintRemovalGuardConsentLock.defaultTimeout,
        _ commit: (CaptureConsent) -> T
    ) -> T {
        guard let defaults else { return commit(.none) }
        func readAndCommit() -> T {
            var consent = CaptureConsent()
            let hardcoreRead = FlintRemovalGuardPreference.Store(
                defaults: defaults, key: FlintRemovalGuardPreference.key
            ).load()
            if hardcoreRead.captureForNewCommitment, case let .value(value, _) = hardcoreRead {
                consent.hardcore = true
                consent.hardcoreGeneration = value.consentID
                consent.hardcoreDisclosedAt = value.disclosedAt
            }
            let finiteRead = FlintRemovalGuardPreference.Store(
                defaults: defaults, key: FlintRemovalGuardPreference.allActiveBlocksKey
            ).load()
            if finiteRead.captureForNewCommitment, case let .value(value, _) = finiteRead {
                consent.finite = value.consentID
                consent.finiteDisclosedAt = value.disclosedAt
            }
            return commit(consent)
        }
        let lock: FlintRemovalGuardConsentLock
        if let lockDirectory {
            lock = FlintRemovalGuardConsentLock(directory: lockDirectory, timeout: timeout)
        } else if defaults === UserDefaults.flintGroup {
            lock = FlintRemovalGuardConsentLock.appGroup(timeout: timeout)
        } else {
            lock = FlintRemovalGuardConsentLock(directory: nil, timeout: timeout)
        }
        return lock.withLock(readAndCommit) ?? commit(.none)
    }

    static func withFiniteConsent<T>(defaults: UserDefaults?, _ commit: (UUID?, Date?) -> T) -> T {
        withConsent(defaults: defaults) { consent in
            commit(consent.finite, consent.finiteDisclosedAt)
        }
    }

    public func status() -> Status { dualStatus().hardcore }

    public func dualStatus() -> DualStatus {
        let report = FlintRemovalGuardReconciler(environment: environment).reconcile()
        var result = DualStatus()
        let acquired = environment.withAuthority {
            result.isAuthorized = environment.isAuthorized()
            let failed = report.decision == .keep || (report.applied && !report.migrated)
                || !report.offFinalized || (result.isAuthorized && !report.applied)
            func status(_ store: FlintRemovalGuardPreference.Store?, end: Date?) -> Status {
                var value = Status()
                switch store?.load() {
                case .absent: break
                case .unavailable, nil: value.unavailable = true
                case let .value(saved, _):
                    value.enabled = saved.enabled
                    value.pendingOffUntil = saved.deferredOffUntil
                    value.pendingOff = saved.deferredOffUntil != nil
                    if saved.enabled { value.label = "Requested" }
                }
                if !result.isAuthorized { value.label = "Unavailable (Screen Time not authorized)" }
                else if failed || value.unavailable { value.unavailable = true; value.label = "Protection state unavailable" }
                else if report.applied, let end { value.label = "On until " + FlintEmergencyPassStatus.dateText(end) }
                return value
            }
            result.hardcore = status(environment.preference, end: report.hardcoreUntil)
            result.allFinite = status(environment.allFinitePreference, end: report.allFiniteUntil)
            result.isUnavailable = failed || result.hardcore.unavailable || result.allFinite.unavailable
            result.effectiveActiveUntil = report.until
            if !result.isAuthorized { result.effectiveLabel = "Unavailable (Screen Time not authorized)" }
            else if result.isUnavailable { result.effectiveLabel = "Protection state unavailable" }
            else if let end = report.until { result.effectiveLabel = "On until " + FlintEmergencyPassStatus.dateText(end) }
            else if result.hardcore.enabled || result.allFinite.enabled { result.effectiveLabel = "Requested" }
        }
        if !acquired {
            result.isUnavailable = true; result.effectiveLabel = "Protection state unavailable"
            result.hardcore.unavailable = true; result.allFinite.unavailable = true
            result.hardcore.label = result.effectiveLabel; result.allFinite.label = result.effectiveLabel
        }
        return result
    }

    public func request(enabled: Bool, disclosureAccepted: Bool = false) -> Change {
        request(scope: .hardcoreOnly, enabled: enabled, disclosureAccepted: disclosureAccepted)
    }

    public func request(scope: FlintRemovalGuardScope, enabled: Bool, disclosureAccepted: Bool) -> Change {
        if enabled && !disclosureAccepted { return .disclosureRequired }
        var result: Change = .unavailable
        _ = environment.withAuthority {
            _ = environment.withConsentLock {
                guard let store = (scope == .hardcoreOnly ? environment.preference : environment.allFinitePreference) else { return }
                let old: FlintRemovalGuardPreference
                switch store.load() {
                case .absent: old = .init()
                case let .value(value, _): old = value
                case .unavailable: return
                }
                // Refuse any preference mutation while a committed Emergency Pass release is
                // pending or unreadable (R1). Otherwise, after recovery expires with
                // releasePending still true, writing a brand-new deferredOffUntil would be
                // immediately finalized off by reconcile() against owners: [] while strict
                // rules remain active.
                guard environment.pendingPassRelease() == false else { return }
                let clock = FlintLedgerInstant(clock: environment.clock).clock
                guard environment.recoveryGate(clock) != .unavailable else { return }
                let decision = FlintRemovalGuard.decidePreferenceChange(to: enabled,
                    owners: environment.currentOwners(clock), clock: clock, scope: scope)
                let next: FlintRemovalGuardPreference
                switch decision {
                case .allow:
                    let continuing = old.enabled && old.disclosureVersion == FlintRemovalGuardPreference.currentDisclosureVersion
                    next = enabled ? .init(enabled: true, disclosedAt: continuing ? old.disclosedAt : clock.now(),
                        disclosureVersion: FlintRemovalGuardPreference.currentDisclosureVersion,
                        consentID: scope == .allFiniteActiveBlocks ? ((continuing ? old.consentID : nil) ?? UUID()) : old.consentID)
                        : .init(enabled: false, disclosedAt: old.disclosedAt, disclosureVersion: old.disclosureVersion,
                                consentID: scope == .hardcoreOnly ? UUID() : nil)
                    result = .saved
                case let .deferUntil(end):
                    // Consent must already exist before a captured guard can defer off.
                    guard old.enabled, old.disclosedAt != nil else { return }
                    next = .init(enabled: true, disclosedAt: old.disclosedAt,
                        disclosureVersion: old.disclosureVersion, deferredOffUntil: end, consentID: old.consentID)
                    result = .deferred(until: end)
                default: return
                }
                do { try store.save(next) } catch { result = .unavailable }
            }
        }
        if result != .unavailable { _ = FlintRemovalGuardReconciler(environment: environment).reconcile() }
        return result
    }
}
#endif
