import Foundation
#if canImport(FamilyControls)
import FamilyControls

/// Counts of genuinely new targets added by a mid-session tightening operation.
public struct FlintSessionTightenAddedCounts: Equatable, Sendable {
    public var applications: Int
    public var categories: Int
    public var webDomains: Int

    public init(applications: Int = 0, categories: Int = 0, webDomains: Int = 0) {
        self.applications = applications
        self.categories = categories
        self.webDomains = webDomains
    }

    public var total: Int { applications + categories + webDomains }
}

/// Separate per-dimension 50-token cap violation details so apps and websites are checked
/// independently without an app overflow masking a simultaneous website overflow (INV-4).
public struct FlintSessionTightenCapOverflow: Equatable, Sendable {
    public var applicationsCount: Int
    public var webDomainsCount: Int
    public var cap: Int

    public init(applicationsCount: Int, webDomainsCount: Int, cap: Int = FlintShieldLimits.tokenCap) {
        self.applicationsCount = applicationsCount
        self.webDomainsCount = webDomainsCount
        self.cap = cap
    }

    public var exceedsApplications: Bool { applicationsCount > cap }
    public var exceedsWebDomains: Bool { webDomainsCount > cap }
    public var exceedsAny: Bool { exceedsApplications || exceedsWebDomains }

    public var message: String {
        switch (exceedsApplications, exceedsWebDomains) {
        case (true, true):
            return "Adding these would reach \(applicationsCount) apps and \(webDomainsCount) websites. Apple's limit is \(cap) each — pick fewer items or use a category for apps."
        case (true, false):
            return "Adding these would reach \(applicationsCount) apps. Apple's limit is \(cap) — pick fewer apps or use a category instead."
        case (false, true):
            return "Adding these would reach \(webDomainsCount) websites. Apple's limit is \(cap) — pick fewer websites instead."
        case (false, false):
            return ""
        }
    }
}

/// Result of `FlintSessionController.tightenBlockList(expectedSessionID:additions:)`.
/// Post-commit UI copy derives strictly from `.applied` vs `.appliedDeferredToFocus`.
public enum FlintSessionTightenOutcome: Equatable {
    /// Merged selection persisted (verified readback) and applied to OS shields immediately.
    case applied(merged: FamilyActivitySelection, added: FamilyActivitySelection, addedCounts: FlintSessionTightenAddedCounts)
    /// Merged selection persisted (verified readback) during a Pomodoro planned rest
    /// (`.rest` or `.longRest`); shields stay clear until the next focus round.
    case appliedDeferredToFocus(merged: FamilyActivitySelection, added: FamilyActivitySelection, addedCounts: FlintSessionTightenAddedCounts)
    /// Draft contained no targets beyond what is already blocked.
    case noNewTargets
    /// No active focus session is running.
    case noActiveSession
    /// The expected session already ended (logically expired or terminated by Emergency Pass).
    case sessionEnded
    /// A different session is now active (`active.id != expectedSessionID`).
    case sessionChanged
    /// Allow List sessions do not support block-list add-only tightening (INV-2).
    case notAllowedForAllowList
    /// An ordinary 5-minute break is currently active (INV-7, Option A).
    case ordinaryBreakActive
    /// Screen Time authorization is not currently approved.
    case notAuthorized
    /// Emergency Pass recovery is currently suspending protection.
    case recoverySuspended
    /// Merged selection would exceed Apple's 50-token cap for apps, websites, or both (INV-4).
    case tokenCapExceeded(FlintSessionTightenCapOverflow)
    /// Another process held the session-transition lock past its timeout.
    case transitionBusy
    /// Storage, authority ledger, frozen snapshot, or shield apply/rollback failed closed.
    case unavailable
}

/// Pure monotonic union and draft evaluation shared by Core and `AddToSessionBlockSheet`.
/// Enforces INV-1 (monotonic superset, preserving `includeEntireCategory` via its immutable
/// initializer) and INV-4 (independent 50-token checks for apps and websites).
public struct FlintSessionTightenDraftEvaluation: Equatable {
    public let merged: FamilyActivitySelection
    public let newlyAdded: FamilyActivitySelection
    public let addedCounts: FlintSessionTightenAddedCounts
    public let duplicateCount: Int
    public let totalDraftCount: Int
    public let capOverflow: FlintSessionTightenCapOverflow

    public var canCommit: Bool {
        addedCounts.total > 0 && !capOverflow.exceedsAny
    }

    /// Pure monotonic set union: never drops tokens from `frozen` or downgrades `includeEntireCategory`.
    public static func evaluate(
        frozen: FamilyActivitySelection,
        additions: FamilyActivitySelection,
        cap: Int = FlintShieldLimits.tokenCap
    ) -> FlintSessionTightenDraftEvaluation {
        var merged = FamilyActivitySelection(
            includeEntireCategory: frozen.includeEntireCategory || additions.includeEntireCategory
        )
        merged.applicationTokens = frozen.applicationTokens.union(additions.applicationTokens)
        merged.categoryTokens = frozen.categoryTokens.union(additions.categoryTokens)
        merged.webDomainTokens = frozen.webDomainTokens.union(additions.webDomainTokens)

        var newlyAdded = FamilyActivitySelection(includeEntireCategory: false)
        newlyAdded.applicationTokens = additions.applicationTokens.subtracting(frozen.applicationTokens)
        newlyAdded.categoryTokens = additions.categoryTokens.subtracting(frozen.categoryTokens)
        newlyAdded.webDomainTokens = additions.webDomainTokens.subtracting(frozen.webDomainTokens)

        let addedCounts = FlintSessionTightenAddedCounts(
            applications: newlyAdded.applicationTokens.count,
            categories: newlyAdded.categoryTokens.count,
            webDomains: newlyAdded.webDomainTokens.count
        )
        let duplicateCount = additions.applicationTokens.intersection(frozen.applicationTokens).count
            + additions.categoryTokens.intersection(frozen.categoryTokens).count
            + additions.webDomainTokens.intersection(frozen.webDomainTokens).count
        let totalDraftCount = additions.applicationTokens.count
            + additions.categoryTokens.count
            + additions.webDomainTokens.count
        let capOverflow = FlintSessionTightenCapOverflow(
            applicationsCount: merged.applicationTokens.count,
            webDomainsCount: merged.webDomainTokens.count,
            cap: cap
        )

        return FlintSessionTightenDraftEvaluation(
            merged: merged,
            newlyAdded: newlyAdded,
            addedCounts: addedCounts,
            duplicateCount: duplicateCount,
            totalDraftCount: totalDraftCount,
            capOverflow: capOverflow
        )
    }

    /// Plain-language headroom hints shown when the frozen selection is approaching Apple's 50-token cap.
    public static func headroomHints(
        for frozen: FamilyActivitySelection,
        threshold: Int = 40,
        cap: Int = FlintShieldLimits.tokenCap
    ) -> [String] {
        var hints: [String] = []
        if frozen.applicationTokens.count >= threshold {
            hints.append("\(frozen.applicationTokens.count) of \(cap) individual apps used.")
        }
        if frozen.webDomainTokens.count >= threshold {
            hints.append("\(frozen.webDomainTokens.count) of \(cap) websites used.")
        }
        return hints
    }

    /// Plain-language status text describing the currently staged additions draft.
    public var statusMessage: String {
        if capOverflow.exceedsAny {
            return capOverflow.message
        }
        if totalDraftCount == 0 {
            return "No new apps or websites chosen yet."
        }
        if addedCounts.total == 0 {
            return "Everything you chose is already blocked in this session."
        }
        var parts: [String] = []
        if addedCounts.applications > 0 {
            parts.append("\(addedCounts.applications) new \(addedCounts.applications == 1 ? "app" : "apps")")
        }
        if addedCounts.categories > 0 {
            parts.append("\(addedCounts.categories) new \(addedCounts.categories == 1 ? "category" : "categories")")
        }
        if addedCounts.webDomains > 0 {
            parts.append("\(addedCounts.webDomains) new \(addedCounts.webDomains == 1 ? "website" : "websites")")
        }
        let joined = parts.joined(separator: ", ")
        if duplicateCount > 0 {
            return "Adding \(joined) (\(duplicateCount) already blocked)."
        }
        return "Adding \(joined)."
    }
}
#endif
