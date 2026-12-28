import Foundation

public enum FlintProtectionTrigger: String, Codable, CaseIterable {
    case launch, foreground, significantTimeChange, timeZoneChange, configEdit, manualRepair

    public var reappliesOpenLimitShields: Bool { self == .launch || self == .manualRepair }
}

@MainActor
public protocol FlintProtectionLayer {
    var domain: String { get }
    func reconcile(trigger: FlintProtectionTrigger) async throws -> FlintArmingHealth.DomainReport
}

@MainActor
struct FlintOpenLimitProtectionLayer: FlintProtectionLayer {
    let domain = "openLimits"
    let reload: (Bool) throws -> FlintArmingHealth.DomainReport

    func reconcile(trigger: FlintProtectionTrigger) async throws -> FlintArmingHealth.DomainReport {
        try reload(trigger.reappliesOpenLimitShields)
    }
}

/// One lifecycle entry point for every layer. Task chaining also serializes across suspension
/// points: a foreground request during launch waits for every launch layer to finish.
@MainActor
public final class FlintProtectionReconciler {
    private let layers: [any FlintProtectionLayer]
    private let persist: (FlintProtectionObservation) -> Void
    private let publish: () -> Void
    private let now: () -> Date
    private let prepare: () async -> Void
    private let storageReady: () -> Bool
    private var tail: Task<FlintProtectionObservation, Never>?

    /// `publish` re-publishes the shared status projection once every layer has reconciled.
    public init(layers: [any FlintProtectionLayer], now: @escaping () -> Date = Date.init,
                persist: @escaping (FlintProtectionObservation) -> Void = { $0.save() },
                storageReady: @escaping () -> Bool = { true },
                prepare: @escaping () async -> Void = {},
                publish: @escaping () -> Void = {}) {
        self.layers = layers
        self.now = now
        self.persist = persist
        self.publish = publish
        self.prepare = prepare
        self.storageReady = storageReady
    }

    @discardableResult
    public func reconcile(trigger: FlintProtectionTrigger) async -> FlintProtectionObservation {
        let previous = tail
        let next = Task { @MainActor in
            _ = await previous?.value
            @MainActor func unavailable() -> FlintProtectionObservation {
                let report = FlintArmingHealth.DomainReport(attempted: 0, failures: [
                    .init(activityName: "schedules", reason: "Saved schedules need recovery. Try again.")])
                return .init(observedAt: now(), trigger: trigger, domains: ["schedules": report])
            }
            guard storageReady() else { return unavailable() }
            await prepare()
            var domains: [String: FlintArmingHealth.DomainReport] = [:]
            for layer in layers {
                guard storageReady() else { return unavailable() }
                do {
                    domains[layer.domain] = try await layer.reconcile(trigger: trigger)
                } catch {
                    domains[layer.domain] = .init(enabled: 0, attempted: 0, armed: 0,
                        failures: [.init(activityName: layer.domain, reason: String(describing: error))])
                }
            }
            guard storageReady() else { return unavailable() }
            let observation = FlintProtectionObservation(observedAt: now(), trigger: trigger, domains: domains)
            persist(observation)
            publish()
            NotificationCenter.default.post(name: .flintProtectionReconciled, object: nil)
            return observation
        }
        tail = next
        return await next.value
    }
}
