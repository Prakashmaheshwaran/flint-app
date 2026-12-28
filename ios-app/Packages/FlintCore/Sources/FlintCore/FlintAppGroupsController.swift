import Foundation

public enum FlintAppGroupMutationError: Error, Equatable, Sendable {
    case deletionBlocked(blockers: [FlintDeletionBlocker], nextOpportunity: Date?, hasOpenEnded: Bool)
    case protectedGroup(String), staleState, unavailable
}

#if canImport(FamilyControls) && canImport(DeviceActivity) && canImport(ManagedSettings)
public final class FlintAppGroupsController {
    private let env: FlintRuleReloadEnvironment
    private var observed: [FlintAppGroup]?
    public convenience init() { self.init(environment: .live) }
    init(environment: FlintRuleReloadEnvironment) { env = environment }

    public func loadGroupsIfAvailable() -> [FlintAppGroup]? {
        FlintRuleStoreLock.withLock(environment: env) { () -> [FlintAppGroup]? in
            guard let defaults = env.defaults else { return nil }
            observed = FlintGroupStore(projectionDefaults: defaults).loadAppGroupsIfAvailable()
            return observed
        } ?? nil
    }

    public func saveGroup(_ group: FlintAppGroup) -> Result<[FlintAppGroup], FlintAppGroupMutationError> {
        mutate(id: group.id, proposal: group)
    }

    public func deleteGroup(id: String) -> Result<[FlintAppGroup], FlintAppGroupMutationError> {
        mutate(id: id, proposal: nil)
    }

    private typealias Outcome = Result<[FlintAppGroup], FlintAppGroupMutationError>
    private func mutate(id: String, proposal: FlintAppGroup?) -> Outcome {
        FlintRuleStoreLock.withLock(environment: env) { () -> Outcome in
            guard let defaults = env.defaults else { return .failure(.unavailable) }
            return FlintSleepPair.access(defaults) { () -> Outcome in
                let store = FlintGroupStore(projectionDefaults: defaults)
                guard let current = store.loadAppGroupsIfAvailable() else { return .failure(.unavailable) }
                let old = current.first { $0.id == id }
                if let observed, observed.first(where: { $0.id == id }) != old { return .failure(.staleState) }
                var next = current
                if var group = proposal {
                    guard !id.isEmpty, group.revision == old?.revision else { return .failure(.staleState) }
                    group.revision = UUID()
                    if let index = current.firstIndex(where: { $0.id == id }) { next[index] = group }
                    else { next.append(group) }
                } else {
                    guard old != nil else { return .failure(.staleState) }
                    next.removeAll { $0.id == id }
                }
                guard env.acceptSave(), store.loadAppGroupsIfAvailable() == current else { return .failure(.staleState) }
                if proposal == nil {
                    switch FlintRuleDeletionGuard.locked(env) {
                    case .allowed: break
                    case .unavailable: return .failure(.unavailable)
                    case let .blocked(items, end, open):
                        return .failure(.deletionBlocked(blockers: items, nextOpportunity: end, hasOpenEnded: open))
                    }
                    do {
                        if try FlintEmergencyPassRuleEffects.sleepConfiguration(from: defaults)?.allowGroupID == id {
                            return .failure(.protectedGroup("Choose another group in Sleep first."))
                        }
                        if let raw = defaults.object(forKey: "flint.focusFilterConfig") {
                            guard let data = raw as? Data else { return .failure(.unavailable) }
                            if try JSONDecoder().decode(FlintFocusFilterConfig.self, from: data).appGroupID == id {
                                return .failure(.protectedGroup("Choose another group in Focus Filter first."))
                            }
                        }
                    } catch { return .failure(.unavailable) }
                    switch FlintRuleDeletionGuard.locked(env, publishing: .groups(next)) {
                    case .allowed: break
                    case .unavailable: return .failure(.unavailable)
                    case let .blocked(items, end, open):
                        return .failure(.deletionBlocked(blockers: items, nextOpportunity: end, hasOpenEnded: open))
                    }
                } else if !store.saveVerified(next) { return .failure(.unavailable) }
                observed = next
                return .success(next)
            } ?? .failure(.unavailable)
        } ?? .failure(.unavailable)
    }
}
#endif
