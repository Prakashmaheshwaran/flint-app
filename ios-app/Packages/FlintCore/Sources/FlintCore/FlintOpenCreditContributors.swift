import Foundation

public enum FlintOpenCreditTargetKind { case application, webDomain }

/// What kind of protection another store is. Shield copy names only the kind; saved rule
/// names never leave the store snapshot.
public enum FlintOpenCreditContributorKind: String, CaseIterable, Comparable, Sendable {
    case session, schedule, timeLimit, safariRestriction

    public static func < (lhs: Self, rhs: Self) -> Bool {
        allCases.firstIndex(of: lhs)! < allCases.firstIndex(of: rhs)!
    }
}

/// Snapshot of one *currently enforcing* non-Open native store. Opaque categories are
/// represented only as restrictions plus proven exceptions; no membership is inferred.
public struct FlintOpenCreditContributor {
    public let kind: FlintOpenCreditContributorKind
    public let applications: Set<String>
    public let webDomains: Set<String>
    /// nil means no category restriction; an empty set means no proven exceptions.
    public let applicationCategoryExceptions: Set<String>?
    public let webCategoryExceptions: Set<String>?
    /// A domain token cannot prove its plaintext domain is a filter exception.
    public let webContentMayBlock: Bool
    public init(kind: FlintOpenCreditContributorKind, applications: Set<String> = [], webDomains: Set<String> = [],
                applicationCategoryExceptions: Set<String>? = nil, webCategoryExceptions: Set<String>? = nil,
                webContentMayBlock: Bool = false) {
        self.kind = kind; self.applications = applications; self.webDomains = webDomains
        self.applicationCategoryExceptions = applicationCategoryExceptions; self.webCategoryExceptions = webCategoryExceptions
        self.webContentMayBlock = webContentMayBlock
    }
}

public struct FlintOpenCreditBlocking: Equatable {
    public let reason: FlintOpenCreditBlock?
    /// Distinct kinds, in `FlintOpenCreditContributorKind` order.
    public let contributors: [FlintOpenCreditContributorKind]
    public static func query(target: String, kind: FlintOpenCreditTargetKind,
                             stores: [FlintOpenCreditContributor]?) -> Self {
        guard let stores else { return .init(reason: .unavailable, contributors: []) }
        var explicit: [FlintOpenCreditContributorKind] = []
        var categories: [FlintOpenCreditContributorKind] = []
        for store in stores {
            let tokens = kind == .application ? store.applications : store.webDomains
            let exceptions = kind == .application ? store.applicationCategoryExceptions : store.webCategoryExceptions
            if tokens.contains(target) { explicit.append(store.kind) }
            if kind == .webDomain && store.webContentMayBlock { explicit.append(store.kind) }
            if let exceptions, !exceptions.contains(target) { categories.append(store.kind) }
        }
        return .init(reason: !categories.isEmpty ? .categoryOverlap : (explicit.isEmpty ? nil : .otherContributor),
                     contributors: Array(Set(explicit + categories)).sorted())
    }
}

public struct FlintOpenCreditStoreRef: Equatable, Hashable, Sendable {
    public let kind: FlintOpenCreditContributorKind
    public let storeName: String
    public init(kind: FlintOpenCreditContributorKind, storeName: String) {
        self.kind = kind
        self.storeName = storeName
    }
}

/// Resolves all non-Open stores that may currently hold a shield for an Open target,
/// including ledger-persisted Hardcore timers (and their unconfirmed/pending teardown
/// states) and `FlintRetainedProtection` receipts. Fails closed (`nil`) when ledger state,
/// retained protection, or timer structure/ownership is unavailable.
enum FlintOpenCreditContributorStores {
    static func resolve(
        base: [(kind: FlintOpenCreditContributorKind, storeName: String)],
        ledgerState: FlintLedgerState?,
        retained: FlintRetainedProtection.Read,
        activeOpenRuleIDs: Set<String> = []
    ) -> [FlintOpenCreditStoreRef]? {
        guard let ledgerState, case let .available(retainedReceipts) = retained else { return nil }
        var refs: [FlintOpenCreditStoreRef] = base.map { .init(kind: $0.kind, storeName: $0.storeName) }

        if ledgerState.instagram != nil {
            refs.append(.init(kind: .schedule, storeName: InstagramCycle.nightStore))
            refs.append(.init(kind: .timeLimit, storeName: InstagramCycle.cycleStore))
        }

        if let cooldowns = ledgerState.usageCooldowns {
            guard cooldowns.ownsRetainedResources else { return nil }
            for rule in cooldowns.rules {
                if (rule.enabled && !rule.retired) || rule.pending || rule.needsRepair {
                    refs.append(.init(kind: .timeLimit, storeName: rule.storeName))
                }
            }
            for retiredStore in cooldowns.retiredStores.sorted() {
                refs.append(.init(kind: .timeLimit, storeName: retiredStore))
            }
        }

        if let block = ledgerState.delayedBlock {
            guard block.hasValidStructure else { return nil }
            if !block.finished || block.needsRepair {
                refs.append(.init(kind: .schedule, storeName: FlintDelayedBlock.storeName))
            }
        }

        for activity in retainedReceipts.keys.sorted() {
            guard let domain = FlintRuleStoreKey.allCases.first(where: { activity.hasPrefix($0.prefix) }),
                  let id = FlintRuleActivity.ruleID(activity, prefix: domain.prefix) else { return nil }
            switch domain {
            case .schedules:
                refs.append(.init(kind: .schedule, storeName: "flint." + id))
            case .limits:
                refs.append(.init(kind: .timeLimit, storeName: "flintL." + id))
            case .openLimits:
                if retainedReceipts[activity]?.cleared != true, !activeOpenRuleIDs.contains(id) {
                    refs.append(.init(kind: .timeLimit, storeName: "flintO." + id))
                }
            }
        }

        var seen = Set<FlintOpenCreditStoreRef>()
        return refs.filter { seen.insert($0).inserted }
    }
}

/// Whether an exhausted Open Limit's only in-Flint exit is the Emergency Pass: every
/// covering cause must deny or defer each ordinary weakening right now (§2). A covering Easy
/// or Harder rule or a live legacy right (§12) allows an ordinary exit, so the shield then
/// names no pass. An inactive cause doesn't block and makes no claim; nor does an empty set.
public enum FlintOpenCreditExit {
    public static func requiresPass(_ covering: [FlintCauseState]) -> Bool {
        guard !covering.isEmpty else { return false }
        return covering.allSatisfy { cause in
            [FlintProtectionAction.toggleOff, .editWeaken, .delete].allSatisfy { action in
                switch FlintProtectionPolicy.decide(action, for: cause) {
                case .deferUntil, .deny: return true
                case .allow, .wait, .notApplicable: return false
                }
            }
        }
    }
}
