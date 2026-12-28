import Foundation

/// A completed reconciliation, persisted under its own key. It records registration evidence,
/// not proof that an extension callback delivered or a shield is visible on the device.
public struct FlintProtectionObservation: Codable, Equatable {
    public let observedAt: Date
    public let trigger: FlintProtectionTrigger
    public let domains: [String: FlintArmingHealth.DomainReport]

    public init(observedAt: Date, trigger: FlintProtectionTrigger,
                domains: [String: FlintArmingHealth.DomainReport]) {
        self.observedAt = observedAt
        self.trigger = trigger
        self.domains = domains
    }

    public func isStale(at now: Date = Date()) -> Bool {
        // A future observation after clock rollback is not fresh evidence either.
        now < observedAt || now.timeIntervalSince(observedAt) > 24 * 60 * 60
    }

    public var failures: [FlintArmingHealth.Failure] {
        domains.sorted { $0.key < $1.key }.flatMap { $0.value.failures }
    }

    private static let key = "flint.protection.lastObservation.v1"

    public static func load(from defaults: UserDefaults? = .flintGroup) -> Self? {
        guard let defaults else { return nil }
        var indexed: Any?
        if defaults.usesRuleIndex {
            guard let directory = FlintSleepPair.directory(defaults),
                  let values = FlintRuleIndex.snapshot(in: directory, file: .health) else { return nil }
            indexed = values[key]
        }
        guard let data = (indexed ?? defaults.object(forKey: key)) as? Data else { return nil }
        // A legacy arming ledger has no observation timestamp/trigger: never invent them.
        return try? JSONDecoder().decode(Self.self, from: data)
    }

    public func save(to defaults: UserDefaults? = .flintGroup) {
        guard let defaults, let data = try? JSONEncoder().encode(self) else { return }
        if defaults.usesRuleIndex {
            guard let directory = FlintSleepPair.directory(defaults) else { return }
            _ = FlintRuleIndex.access(in: directory, file: .health, replacing: [Self.key: data])
        } else {
            defaults.set(data, forKey: Self.key)
        }
    }
}

/// Share this event across the app and Core CRUD paths, without touching FlintGroupStore.
extension Notification.Name {
    public static let flintProtectionConfigurationChanged = Notification.Name("flint.protection.configurationChanged")
    public static let flintProtectionReconciled = Notification.Name("flint.protection.reconciled")
}
