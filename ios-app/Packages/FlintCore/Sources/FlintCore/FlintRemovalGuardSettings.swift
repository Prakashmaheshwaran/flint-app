import Foundation
#if canImport(FamilyControls) && canImport(ManagedSettings) && canImport(DeviceActivity)

/// Preference decisions share the exact authority and inventory used by enforcement.
public struct FlintRemovalGuardSettings {
    public static let disclosure = "This asks Screen Time to restrict app deletion device-wide, including apps other than Flint. Screen Time permission can still be revoked in iOS Settings. The guard ends when the finite Hardcore block ends, and the Emergency Pass releases it. Recovery is in Flint → You → Emergency Pass, or iOS Settings → Screen Time. Availability and behavior vary by iOS version; Flint cannot promise that every version honors the restriction."

    public static let allFiniteDisclosure = "Flint will ask Screen Time to prevent deleting any app on this iPhone, including Flint. This applies to new timed focus sessions, active schedules and Sleep, cooldowns, delayed blocks from the start of grace, and active daily limits. Turning this off won’t release existing restrictions until those blocks end. Using an available Emergency Pass releases the restriction. You can revoke Flint’s access in iOS Settings → Screen Time at any time. Results vary by iOS version."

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

    // Serialize independent starts with the preference writer, without invoking
    // pass preparation from monitor callbacks. Contention must not lose a threshold
    // or infer consent: commit the underlying event without a new guard capture.
    static func withFiniteConsent<T>(defaults: UserDefaults?, _ commit: (UUID?, Date?) -> T) -> T {
        guard let defaults else { return commit(nil, nil) }
        func readAndCommit() -> T {
            let read = FlintRemovalGuardPreference.Store(defaults: defaults,
                key: FlintRemovalGuardPreference.allActiveBlocksKey).load()
            guard read.captureForNewCommitment, case let .value(value, _) = read else { return commit(nil, nil) }
            return commit(value.consentID, value.disclosedAt)
        }
        if defaults !== UserDefaults.flintGroup { return readAndCommit() }
        return FlintSessionController().withTransition(readAndCommit) ?? commit(nil, nil)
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
            guard let store = (scope == .hardcoreOnly ? environment.preference : environment.allFinitePreference) else { return }
            let old: FlintRemovalGuardPreference
            switch store.load() {
            case .absent: old = .init()
            case let .value(value, _): old = value
            case .unavailable: return
            }
            if old.deferredOffUntil != nil, environment.pendingPassRelease() != false { return }
            let clock = FlintLedgerInstant(clock: environment.clock).clock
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
        if result != .unavailable { _ = FlintRemovalGuardReconciler(environment: environment).reconcile() }
        return result
    }
}
#endif
