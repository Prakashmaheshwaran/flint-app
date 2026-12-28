import Foundation
#if canImport(FamilyControls) && canImport(ManagedSettings) && canImport(DeviceActivity)
import FamilyControls
import DeviceActivity

@MainActor
private struct FlintLiveProtectionLayer: FlintProtectionLayer {
    let domain: String
    let run: (FlintProtectionTrigger) throws -> FlintArmingHealth.DomainReport

    func reconcile(trigger: FlintProtectionTrigger) async throws -> FlintArmingHealth.DomainReport {
        try run(trigger)
    }
}

@MainActor
struct FlintWebProtectionLayer: FlintProtectionLayer {
    let domain = "webRestrictions"
    let run: () -> FlintArmingHealth.DomainReport

    init(run: @escaping () -> FlintArmingHealth.DomainReport = FlintWebRestrictionHostReconciler.reconcileLive) {
        self.run = run
    }

    func reconcile(trigger: FlintProtectionTrigger) async throws -> FlintArmingHealth.DomainReport {
        let work = run
        return await Task.detached(priority: .userInitiated) { work() }.value
    }
}

extension FlintProtectionReconciler {
    /// Live environments for `shared` domain layers that defer removal-guard reconciliation
    /// until the final `removalGuard` layer, strictly AFTER every domain has repaired any
    /// clock- or timezone-shifted schedules (P0-5).
    private static var liveRulesDeferringGuard: FlintRuleReloadEnvironment {
        var env = FlintRuleReloadEnvironment.live
        env.reconcileRemovalGuard = {}
        return env
    }

    private static var liveSessionDeferringGuard: FlintSessionEnvironment {
        var env = FlintSessionEnvironment.live
        env.reconcileRemovalGuard = {}
        return env
    }

    private static var liveUsageDeferringGuard: FlintUsageEngineEnvironment {
        var env = FlintUsageEngineEnvironment.live
        env.rulesEnvironment = liveRulesDeferringGuard
        return env
    }

    private static let hostDeletePassGate = FlintHostDeletePassGate()

    /// Shared across scenes as well as tabs. No view model owns protection startup.
    public static let shared = FlintProtectionReconciler(layers: [
        FlintLiveProtectionLayer(domain: "session") { _ in
            guard let group = FlintGroupStore() else { throw FlintSessionError.appGroupUnavailable }
            let controller = FlintSessionController(environment: liveSessionDeferringGuard)
            let recovery = controller.reconcile()
            // Recovery can replace the session's monitor name. Observe the newly persisted
            // session, and require its schedule as well as its presence in the native list.
            let active = controller.activeSession
            let center = DeviceActivityCenter()
            let observed = center.activities.filter { center.schedule(for: $0) != nil }.map(\.rawValue)
            let report = FlintSessionProtectionReport.make(active: active, recovery: recovery,
                health: FlintSessionHealth.load(), observedActivities: observed,
                hasActiveSessionRecord: group.hasActiveSessionRecord(),
                scheduleIsCurrent: active.map { FlintSessionAutoClearPlan.isCurrent(for: $0, in: .autoupdatingCurrent) } ?? true)
            group.updateArmingHealthDomain("session", with: report)
            return report
        },
        FlintLiveProtectionLayer(domain: "schedules") { _ in
            guard let group = FlintGroupStore() else { throw FlintSessionError.appGroupUnavailable }
            FlintSchedulesController(environment: liveRulesDeferringGuard).reload(
                allowHostDeletes: hostDeletePassGate.allowed
            )
            return group.loadArmingHealth().domains["schedules"] ?? missingReport("schedules")
        },
        FlintLiveProtectionLayer(domain: "limits") { _ in
            guard let group = FlintGroupStore() else { throw FlintSessionError.appGroupUnavailable }
            FlintLimitsController(environment: liveRulesDeferringGuard).reload(
                allowHostDeletes: hostDeletePassGate.allowed
            )
            return group.loadArmingHealth().domains["limits"] ?? missingReport("limits")
        },
        FlintOpenLimitProtectionLayer { reapplyShields in
            guard let group = FlintGroupStore() else { throw FlintSessionError.appGroupUnavailable }
            // Preserve launch re-shielding. Foreground/time/config reconciliation must not
            // revoke a released grant by blindly applying the full selection (B5 owns grants).
            FlintOpenLimitsController(environment: liveRulesDeferringGuard).reload(
                reapplyShields: reapplyShields,
                allowHostDeletes: hostDeletePassGate.allowed
            )
            return group.loadArmingHealth().domains["openLimits"] ?? missingReport("openLimits")
        },
        FlintWebProtectionLayer(),
        FlintLiveProtectionLayer(domain: "usageCooldowns") { _ in
            _ = FlintEditDelayStore().reconcileSetting()
            let controller = FlintUsageCooldownController(environment: liveUsageDeferringGuard)
            if hostDeletePassGate.allowed {
                _ = controller.commitMaturedHostDeletes(reconcileAfterDelete: false)
            }
            return controller.reconcile(reconcileRemovalGuard: false)
        },
        FlintLiveProtectionLayer(domain: "delayedBlock") { _ in
            FlintDelayedBlockController(environment: liveUsageDeferringGuard).reconcile(reconcileRemovalGuard: false)
        },
        FlintLiveProtectionLayer(domain: "removalGuard") { _ in
            let report = FlintRemovalGuardReconciler.reconcile()
            if #available(iOS 17.4, *) {
                _ = FlintInstagram.completeDeferredRemovalGuard(guardApplied: report.applied)
            }
            return removalGuardReport(report)
        }
    ], storageReady: { FlintSleepPair.readyForReconciler(.flintGroup) }, prepareTrigger: { trigger in
        hostDeletePassGate.resetForPass()
        // Establish positive rule initialization before session/pass startup creates its own
        // protection evidence. Existing installations and unavailable domains are untouched.
        if !FlintRuleStoreLock.prepareInitialization(environment: .live, timeout: 0) {
            // A busy cold-launch lock must not spin the main actor. Keep preparation ordered
            // before all layers while the bounded retry runs on a worker thread.
            await Task.detached(priority: .userInitiated) {
                _ = FlintRuleStoreLock.prepareInitialization(environment: .live)
            }.value
        }
        // Snapshot pre-observation raw anchors across ALL deletion-guard domains under
        // `FlintRuleStoreLock` BEFORE `FlintInstagram.reconcile` or any layer can re-anchor
        // or retire a domain after reboot (`3B-1`, `3B-2`). Fail closed on lock timeout.
        let (rawAnchorsValid, instant) = await Task.detached(priority: .userInitiated) {
            let valid = FlintRuleStoreLock.withLock(environment: .live) {
                FlintRuleArbiter.allRuleDomainsRawAnchorsValidOnCurrentBoot(environment: .live)
            } ?? false
            return (valid, FlintLedgerInstant(clock: .system))
        }.value
        hostDeletePassGate.evaluate(trigger: trigger, rawAnchorsValid: rawAnchorsValid, instant: instant)
        if #available(iOS 17.4, *) {
            await Task.detached(priority: .utility) {
                FlintInstagram.reconcile(reconcileRemovalGuard: false)
            }.value
        }
    }, publish: {
        // The host initializes the ledger (and runs its one-time legacy pass import) so
        // read-only peeks — extensions, the shield, App detail — find it (ADR-012 §8, §12).
        // Only before its durable initialization marker exists (first launch of this build): a
        // normal launch takes no ledger lock here, and a corrupt ledger isn't re-read each time.
        if FlintGroupStore()?.isProtectionStateReadable() != true {
            _ = FlintProtectionLedger.appGroup()?.read()
        }
        FlintProtectionStatus.publishAfterCommit(writer: .host)
        if Bundle.main.bundleURL.pathExtension == "app" {
            FlintCompletionNotifier.shared.reconcileHeadsUpWarnings()
        }
    })

    static func removalGuardReport(_ report: FlintRemovalGuardReconciler.Report) -> FlintArmingHealth.DomainReport {
        .init(enabled: report.decision == .deny ? 1 : 0, attempted: report.decision == .keep ? 0 : 1,
            armed: report.applied && report.decision == .deny ? 1 : 0,
            failures: report.decision != .keep && !(report.applied && report.migrated && report.offFinalized)
                ? [.init(activityName: "removalGuard",
                    reason: "Removal guard state could not be applied. The previous setting was retained.")] : [])
    }

    private static func missingReport(_ domain: String) -> FlintArmingHealth.DomainReport {
        .init(enabled: 0, attempted: 0, armed: 0,
              failures: [.init(activityName: domain, reason: "No arming report was recorded.")])
    }
}
#endif
