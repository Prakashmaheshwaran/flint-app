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
            var ranNonGuardLayer = false
            var ranRemovalGuard = false
            var domains: [String: FlintArmingHealth.DomainReport] = [:]
            @MainActor func runDeferredRemovalGuardIfNeeded() async {
                guard ranNonGuardLayer, !ranRemovalGuard,
                      let guardLayer = layers.first(where: { $0.domain == "removalGuard" }) else { return }
                ranRemovalGuard = true
                do {
                    domains[guardLayer.domain] = try await guardLayer.reconcile(trigger: trigger)
                } catch {
                    domains[guardLayer.domain] = .init(enabled: 0, attempted: 0, armed: 0,
                        failures: [.init(activityName: guardLayer.domain, reason: String(describing: error))])
                }
            }
            @MainActor func unavailable() async -> FlintProtectionObservation {
                await runDeferredRemovalGuardIfNeeded()
                let report = FlintArmingHealth.DomainReport(attempted: 0, failures: [
                    .init(activityName: "schedules", reason: "Saved schedules need recovery. Try again.")])
                var resultDomains = domains
                resultDomains["schedules"] = report
                return .init(observedAt: now(), trigger: trigger, domains: resultDomains)
            }
            guard storageReady() else { return await unavailable() }
            await prepare()
            ranNonGuardLayer = true
            for layer in layers {
                if layer.domain == "removalGuard" && ranRemovalGuard { continue }
                if layer.domain != "removalGuard" {
                    guard storageReady() else { return await unavailable() }
                }
                do {
                    domains[layer.domain] = try await layer.reconcile(trigger: trigger)
                } catch {
                    domains[layer.domain] = .init(enabled: 0, attempted: 0, armed: 0,
                        failures: [.init(activityName: layer.domain, reason: String(describing: error))])
                }
                if layer.domain == "removalGuard" {
                    ranRemovalGuard = true
                } else {
                    ranNonGuardLayer = true
                }
            }
            guard storageReady() else { return await unavailable() }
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
