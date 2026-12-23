package com.flint.peakfocus.core.history

import android.content.Context
import com.flint.peakfocus.core.datastore.FlintPreferences
import com.flint.peakfocus.core.datastore.ProtectionClock
import com.flint.peakfocus.core.datastore.ruleCauseKey
import com.flint.peakfocus.core.model.AccessClockStamp
import com.flint.peakfocus.core.model.ActiveRulesHolder
import com.flint.peakfocus.core.model.BlockRule
import com.flint.peakfocus.core.model.StorageState
import java.io.File
import java.time.Instant
import java.time.LocalDate
import java.time.ZoneId
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.flow.flow
import kotlinx.coroutines.flow.flowOf
import kotlinx.coroutines.flow.flowOn
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.coroutines.CancellationException

/** Independent IO collector: enforcement never awaits history, disk sync or notifications. */
object FocusHistoryBridge {
    @Volatile private var history: FocusHistoryStore? = null
    @Volatile private var guardStore: RecoveryChallengeGuardStore? = null
    @Volatile private var reconciler: HistoryReconciler? = null
    @Volatile private var observedEvents: HistoryObservedQueue? = null
    private val deliveryHealth = HistoryDeliveryHealth()
    private var job: Job? = null
    @Volatile private var watchJob: Job? = null

    @Synchronized fun store(context: Context): FocusHistoryStore = history ?: run {
        val dir = File(context.applicationContext.filesDir, "focus-history")
        FocusHistoryStore(
            directory = dir,
            // Keystore-backed HMAC where the device supports it; a per-install key file is the
            // fallback so a checkpoint is never silently unverifiable on a healthy install.
            authenticator = FallbackCheckpointAuthenticator(
                KeystoreCheckpointAuthenticator(),
                HmacCheckpointAuthenticator.loadOrCreate(dir),
            ),
        ).also { history = it }
    }

    private fun historyDir(context: Context): File =
        File(context.applicationContext.filesDir, "focus-history")

    @Synchronized fun recoveryGuard(context: Context): RecoveryChallengeGuardStore =
        guardStore ?: RecoveryChallengeGuardStore(historyDir(context)).also { guardStore = it }

    /** App-shell probe: true only while the real service instance is connected and beating. */
    @Volatile private var enforcementProbe: () -> Boolean = { false }

    fun configureEnforcementProbe(probe: () -> Boolean) {
        enforcementProbe = probe
    }

    /** True while the app shell's live enforcement probe reports a healthy service. */
    fun enforcementReady(): Boolean = enforcementProbe()

    /**
     * Established protection = enabled permanent (non-session) rules, combined with their
     * actual blocking semantics. History does not retain pre-miss package lists, so this is
     * the smallest defensible freeze source.
     *
     * A block-list rule blocks its own apps; an allow-list rule blocks everything except its
     * apps. The combined policy therefore is:
     * - no allow-list rule: the union of blocked apps, represented as a block list;
     * - any allow-list rule: the intersection of every allow list, minus every explicitly
     *   blocked app, represented as one allow list.
     *
     * An empty result means the policy cannot be represented by a valid Timer (an empty
     * allow list would block Flint's own recovery surface), so callers decline to bind
     * rather than invert the user's exceptions.
     *
     * Only rules enforcing at [atMillis] participate, using the same schedule and expiry
     * semantics as the blocking engine ([BlockDecisionEngine.isEnforcingAt]). Evaluating the
     * stored freeze instant at commit makes a schedule boundary crossing harmless while a
     * genuine definition change still alters the result.
     */
    data class EstablishedProtection(
        val packages: List<String>,
        val allowListMode: Boolean,
        /** Canonical digest of the durable definitions that actually enforced at the instant. */
        val definitionFingerprint: String,
        /** Stable ids of those rules, so later validation does not depend on live runtime state. */
        val ruleIds: List<String>,
    )

    /**
     * @param rules the enforcement view (projected, runtime evaluation attached)
     * @param rawRules the same rules from the durable store, unprojected
     * @param stamp the instant both views describe
     * @return null when the two views disagree about a rule identity (never freeze an
     *   unproven policy)
     */
    fun establishedProtection(
        rules: List<BlockRule> = when (val state = ActiveRulesHolder.dataStoreState) {
            is StorageState.Ready -> state.value
            else -> emptyList()
        },
        rawRules: List<BlockRule> = rules,
        atMillis: Long = System.currentTimeMillis(),
        zone: ZoneId = ZoneId.systemDefault(),
        stamp: AccessClockStamp = AccessClockStamp(atMillis, atMillis, "no-runtime"),
        zoneForRule: (BlockRule) -> ZoneId = { zone },
    ): EstablishedProtection? {
        // Exactly the engine's per-rule gate (runtime evaluation first, then schedule/expiry).
        val effectiveIds = RecoveryProtectionSelection.effectiveRuleIds(rules, stamp, zone)
        val byId = rawRules.associateBy { it.id }
        if (effectiveIds.any { it !in byId }) return null
        val effective = effectiveIds.map { byId.getValue(it) }
        val (packages, allowListMode) = RecoveryProtectionSelection.policy(effective)
        return EstablishedProtection(
            packages = packages,
            allowListMode = allowListMode,
            // The complete permanent configuration eligible at the instant, from durable
            // fields only: a projected occurrence expiry is never used, and a rule added later
            // that would have enforced then changes this digest.
            definitionFingerprint = RecoveryProtectionSelection.completeDefinitionFingerprint(
                rawRules, atMillis, zone, zoneForRule,
            ),
            ruleIds = effectiveIds.toList(),
        )
    }

    /** The single stamp and selection a recovery bind may use. */
    data class RecoveryBindingSelection(
        val stamp: AccessClockStamp,
        val established: EstablishedProtection,
    )

    /**
     * Pure bind-time decision: require the view's captured stamp, require the challenge's
     * civil days to correspond to that exact instant, and select enforcement with the same
     * stamp. Returns null (decline the bind) instead of substituting a new clock sample.
     */
    fun recoveryBindingSelection(
        view: ActiveRulesHolder.DataStoreView?,
        challenge: StreakRecoveryPolicy.Challenge,
        zone: ZoneId = ZoneId.systemDefault(),
    ): RecoveryBindingSelection? {
        val stamp = view?.at ?: return null
        val day = Instant.ofEpochMilli(stamp.wallEpochMs).atZone(zone).toLocalDate()
        // A stale offer across midnight must not be frozen under the next day's stamp.
        if (challenge.recoveryDay != day || challenge.missedDay != day.minusDays(1)) return null
        // The engine evaluates each configured rule in its saved occurrence zone.
        val savedZones = view.projected.mapNotNull { rule ->
            rule.runtime?.zoneId?.let { id -> runCatching { ZoneId.of(id) }.getOrNull() }
                ?.let { rule.id to it }
        }.toMap()
        val established = establishedProtection(
            view.projected, view.durable, stamp.wallEpochMs, zone, stamp,
            zoneForRule = { savedZones[it.id] ?: zone },
        ) ?: return null
        return RecoveryBindingSelection(stamp, established)
    }

    fun establishedProtectionPackages(
        rules: List<BlockRule> = when (val state = ActiveRulesHolder.dataStoreState) {
            is StorageState.Ready -> state.value
            else -> emptyList()
        },
        atMillis: Long = System.currentTimeMillis(),
        zone: ZoneId = ZoneId.systemDefault(),
    ): Pair<List<String>, Boolean> = establishedProtection(rules, atMillis = atMillis, zone = zone)
        ?.let { it.packages to it.allowListMode } ?: (emptyList<String>() to false)

    /** Result of an off-main bind; [threadName] exists so tests can prove the IO hop. */
    data class RecoveryBindingResult(
        val profile: StreakRecoveryProtection.BoundProfile?,
        val threadName: String,
    )

    /**
     * Bind the recovery freeze away from the UI thread. Composition must never perform this
     * durable write, and callers must not treat a null profile as "challenge ready".
     */
    /** Durable, unprojected rule templates - never the clock-projected enforcement view. */
    private suspend fun rawRules(context: Context): List<BlockRule> =
        FlintPreferences.blockRules(context.applicationContext).rulesOrError.first()

    suspend fun bindRecoveryProtectionOnIo(
        context: Context,
        challenge: StreakRecoveryPolicy.Challenge,
    ): RecoveryBindingResult = kotlinx.coroutines.withContext(kotlinx.coroutines.Dispatchers.IO) {
        // One atomic read: raw definitions and the enforcement projection come from the same
        // captured snapshot, projected with one clock stamp.
        val view = when (val state = ActiveRulesHolder.dataStoreView()) {
            is StorageState.Ready -> state.value
            else -> null
        }
        // One captured stamp, used unchanged. A missing stamp declines the bind instead of
        // sampling a second clock that the projection did not use.
        val selection = recoveryBindingSelection(view, challenge)
            ?: return@withContext RecoveryBindingResult(null, Thread.currentThread().name)
        val profile = bindRecoveryProtection(
            context, challenge, selection.stamp.wallEpochMs,
            requireNotNull(view).projected, view.durable, selection.stamp,
            // Freeze the selection's policy verbatim: recomputing it in the device zone would
            // re-evaluate saved occurrence zones differently and could deny recovery for an
            // unchanged schedule.
            established = selection.established,
        )
        RecoveryBindingResult(profile, Thread.currentThread().name)
    }

    /** Freeze established targets once for the active recovery offer day. */
    fun bindRecoveryProtection(
        context: Context,
        challenge: StreakRecoveryPolicy.Challenge,
        now: Long = System.currentTimeMillis(),
        rules: List<BlockRule>? = null,
        rawRules: List<BlockRule>? = null,
        stamp: AccessClockStamp? = null,
        /** The bind-time selection's policy; when supplied it is frozen verbatim. */
        established: EstablishedProtection? = null,
    ): StreakRecoveryProtection.BoundProfile? {
        val projected = rules ?: when (val state = ActiveRulesHolder.dataStoreState) {
            is StorageState.Ready -> state.value
            else -> emptyList()
        }
        val raw = rawRules ?: projected
        // The caller's selection already evaluated each rule in its saved occurrence zone with
        // the captured stamp. Recomputing here in the device zone could make an unchanged
        // schedule look edited and deny recovery, so the selection wins when present.
        val effective = established ?: establishedProtection(
            projected, raw, now, ZoneId.systemDefault(),
            stamp ?: AccessClockStamp(now, now, "no-runtime"),
        ) ?: return null
        return recoveryGuard(context).ensureFrozen(
            packageNames = effective.packages,
            allowListMode = effective.allowListMode,
            recoveryDay = challenge.recoveryDay,
            missedDay = challenge.missedDay,
            frozenAt = now,
            // A new challenge needs fresh independent enforcement, not a Settings string.
            healthyNow = enforcementProbe(),
            definitionFingerprint = effective.definitionFingerprint,
            definitionRuleIds = effective.ruleIds,
        )
    }

    /** Commit a recovery bridge only after a durable history append. */
    suspend fun tryCommitStreakRecovery(
        context: Context,
        zone: ZoneId = ZoneId.systemDefault(),
        protectionActive: Boolean = true,
    ): StreakRecoveryCommitter.Result {
        val guard = recoveryGuard(context)
        val protection = guard.current()
        // Credit requires the frozen protection to still match the live selection: changing the
        // permanent rules or the selection mid-challenge earns nothing, even if the session
        // started while the freeze was intact.
        val selectionState = ActiveRulesHolder.dataStoreState
        val selectionReady = selectionState is StorageState.Ready
        // Validate the durable definitions that were frozen for this challenge. Rule ids were
        // recorded at bind, so this never consults today's runtime evaluation, and a normal
        // schedule boundary cannot change the answer.
        val raw = runCatching { rawRules(context) }.getOrNull()
        // Saved occurrence zones live in the durable editor sidecar, not in the rule rows.
        // Unreadable state fails closed rather than guessing the device zone.
        val savedZones = runCatching {
            when (val state = FlintPreferences.editorCommitments(context.applicationContext)
                .state.first { it !is StorageState.Loading }) {
                is StorageState.Ready -> state.value.causes
                    .filterKeys { it.startsWith("rule:") }
                    .mapValues { (_, cause) -> cause.zoneId }
                else -> null
            }
        }.getOrNull()
        val definitionsReady = raw != null && savedZones != null
        // A legacy profile has no digest or ids, so it cannot prove continuity and fails closed
        // like a foreign watch generation.
        val definitionMismatch = protection != null && definitionsReady &&
            !RecoveryProtectionSelection.matches(
                protection.definitionRuleIds,
                protection.definitionFingerprint,
                protection.fingerprint,
                protection.allowListMode,
                raw!!,
                // Evaluate the candidate definitions at the original freeze instant.
                protection.frozenAt,
                zone,
                zoneForRule = { rule ->
                    savedZones?.get(ruleCauseKey(rule.id))
                        ?.let { id -> runCatching { ZoneId.of(id) }.getOrNull() }
                        ?: zone
                },
            )
        return StreakRecoveryCommitter.tryCommit(
            store = store(context),
            zone = zone,
            activeSessionIds = activeSessionIds?.value.orEmpty(),
            protection = protection,
            // Commit-time enforcement proof: the service must still be live *now* and the durable
            // latch must be clean. An unready selection is transient; a changed selection is a
            // separate, permanent rejection.
            protectionActive = protectionActive && enforcementProbe() &&
                guard.isEnforcementIntact() && selectionReady && definitionsReady,
            protectionMatchesSelection = !definitionMismatch,
            onCommitted = { protection?.recoveryDay?.let { guard.clearIfDay(it) } },
        )
    }

    fun markRecoveryEnforcementBroken(context: Context) {
        recoveryGuard(context).markEnforcementBroken()
    }

    /** Active freeze for Timer lock / Insights copy. Clears itself after the recovery day. */
    fun activeRecoveryProtection(context: Context, today: LocalDate): StreakRecoveryProtection.BoundProfile? {
        val guard = recoveryGuard(context).current() ?: return null
        if (guard.recoveryDay != today) {
            recoveryGuard(context).clear()
            return null
        }
        return guard
    }

    val activeSessionIds: StateFlow<Set<String>>? get() = reconciler?.activeSessionIds

    fun noteOpenIntercepted(ruleId: String?, at: Long) { observedEvents?.offer(HistoryObservedEvent.Open(ruleId, at)) }
    fun noteBreakGranted(ruleId: String?, until: Long, at: Long) { observedEvents?.offer(HistoryObservedEvent.Break(ruleId, at, until)) }
    fun noteEndRoute(ruleId: String, route: String, at: Long) { observedEvents?.offer(HistoryObservedEvent.End(ruleId, at, route)) }
    fun noteLifecycleEventsDropped() { deliveryHealth.noteEventsDropped() }

    suspend fun clear(context: Context): Boolean {
        val observer = reconciler ?: return false
        if (!observer.ready.value || observer.diagnostic.value != null) return false
        return store(context).clear {
            // Read fresh owner authority under clear's history lock. A lagging observer
            // or a past logical plan must not discard an actually running STARTED.
            val latest = historyRulesSnapshot(ActiveRulesHolder.dataStoreState)
            if (latest !is HistoryRulesSnapshot.Ready) null else latest.rules
                .filter { it.isActiveAt(System.currentTimeMillis()) }.mapTo(mutableSetOf()) { it.id }
        }
    }

    suspend fun retry(context: Context): Boolean = withContext(Dispatchers.IO) {
        val observer = reconciler ?: return@withContext false
        try {
            store(context).load()
            val state = ActiveRulesHolder.dataStoreState
            observer.collectSnapshots(flowOf(historyRulesSnapshot(state)))
            state is StorageState.Ready && observer.ready.value && store(context).snapshots.value.readable
        } catch (e: CancellationException) { throw e }
        catch (_: Exception) { false }
    }

    /** UI clock ticks re-bucket at midnight and after travel without disk reads on main. */
    fun summaries(context: Context): Flow<FocusSummary?> {
        val observer = reconciler ?: return flowOf(null)
        val ticker = flow { while (true) { emit(System.currentTimeMillis()); delay(1_000) } }
        return deliveryHealth.applyTo(combine(store(context).snapshots, observer.activeSessionIds, observer.ready, observer.diagnostic, ticker) {
                snapshot, active, ready, diagnostic, now ->
            when {
                !ready && diagnostic == null -> null
                !ready -> FocusSummary(HistoryAvailability.UNAVAILABLE, emptyList(), emptyList(), 0)
                else -> FocusHistoryAggregator.summarize(
                    snapshot.copy(degraded = snapshot.degraded || diagnostic != null), now, ZoneId.systemDefault(), active)
            }
        }).flowOn(Dispatchers.Default)
    }

    @Synchronized fun start(
        context: Context,
        scope: CoroutineScope,
        enforcementProbe: () -> Boolean = { false },
    ) {
        if (job?.isActive == true) return
        val app = context.applicationContext
        configureEnforcementProbe(enforcementProbe)
        val store = store(app)
        val observer = HistoryReconciler(store, authoritativeSnapshot = {
            historyRulesSnapshot(ActiveRulesHolder.dataStoreState)
        }, recoveryGrant = { rule ->
            // A challenge only credits sessions that started under the frozen selection. The
            // freeze must still be live for today AND this session's own accepted targets must
            // match its fingerprint; otherwise the start is recorded without a grant. Enabled
            // permanent rules are not evidence: a scheduled rule outside its window enforces
            // nothing while the Timer runs.
            val freeze = activeRecoveryProtection(app, LocalDate.now())
            freeze?.fingerprint?.takeIf { frozen ->
                frozen.isNotBlank() && frozen == rule.protectionFingerprint
            }
        }).also { reconciler = it }
        observedEvents = HistoryObservedQueue(scope, HistoryObservedWriter(store)::record)
        FocusCompletionNotifier.start(app, scope, store, observer.ready)
        job = scope.launch(Dispatchers.IO) {
            store.load()
            val rules = historyOwnerSnapshots()
            observer.collectSnapshots(rules.withDeadlineObservations(
                hasTerminal = { id -> store.snapshots.value.events.any { it.session == id && it.knownType?.terminal == true } },
                hasStarted = { id -> store.snapshots.value.events.any { it.session == id && it.knownType == HistoryEventType.STARTED } },
            ))
        }
        // Path A can drop while the challenge runs (accessibility turned off). One healthy sample
        // followed by a drop permanently voids the day's credit; re-enabling cannot restore it.
        watchJob = scope.launch(Dispatchers.IO) {
            // Off the main thread, and before the first health sample: a freeze bound by a
            // previous process cannot prove continuity, so it is latched first.
            val guard = recoveryGuard(app)
            guard.noteWatchStarted()
            RecoveryEnforcementWatch.watch(
                guard = guard,
                freezeActive = { activeRecoveryProtection(app, LocalDate.now()) != null },
                pathAHealthy = enforcementProbe,
                // The bind already verified enforcement (healthyNow), so the first drop must
                // latch instead of waiting for a later healthy sample.
                initiallyHealthy = guard.isEnforcementIntact(),
                // A challenge bound after this watcher started re-seeds from that verification.
                binding = { guard.activeBinding() },
            )
        }
    }
}
