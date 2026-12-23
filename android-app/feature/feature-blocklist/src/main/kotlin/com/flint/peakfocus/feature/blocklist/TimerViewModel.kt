package com.flint.peakfocus.feature.blocklist

import android.content.Context
import android.content.pm.ApplicationInfo
import android.util.Log
import androidx.lifecycle.ViewModel
import androidx.lifecycle.ViewModelProvider
import androidx.lifecycle.viewModelScope
import com.flint.peakfocus.core.datastore.BlockRulesStore
import com.flint.peakfocus.core.datastore.FlintPreferences
import com.flint.peakfocus.core.datastore.EditorCommitmentStore
import com.flint.peakfocus.core.datastore.EditorChange
import com.flint.peakfocus.core.datastore.EditorCommitResult
import com.flint.peakfocus.core.datastore.EditorSafety
import com.flint.peakfocus.core.datastore.EditorCommitmentState
import com.flint.peakfocus.core.datastore.TimerStartResult
import com.flint.peakfocus.core.datastore.HarderWaitStore
import com.flint.peakfocus.core.datastore.ProtectionClock
import com.flint.peakfocus.core.model.AccessClockStamp
import com.flint.peakfocus.core.model.StorageState
import com.flint.peakfocus.blocking.engine.HarderWaitPolicy
import com.flint.peakfocus.blocking.engine.trustedElapsedMs
import com.flint.peakfocus.core.datastore.readyValues
import com.flint.peakfocus.core.history.FocusHistoryBridge
import com.flint.peakfocus.core.history.StreakRecoveryProtection
import com.flint.peakfocus.core.model.AppGroup
import com.flint.peakfocus.core.model.AppRef
import com.flint.peakfocus.core.model.BlockRule
import com.flint.peakfocus.core.model.BreakLevel
import com.flint.peakfocus.core.model.EnforcementSignals
import com.flint.peakfocus.core.model.PomodoroPlan
import com.flint.peakfocus.blocking.overlay.ProtectionStatus
import com.flint.peakfocus.blocking.overlay.ProtectionStatusHub
import com.flint.peakfocus.permissions.AccessibilityPermission
import com.flint.peakfocus.permissions.OverlayPermission
import com.flint.peakfocus.permissions.UsageAccess
import java.util.UUID
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/** Timer UI owns a draft; the rule store owns every active session and its deadline. */
internal class TimerViewModel(
    private val rulesStore: BlockRulesStore,
    private val loadInstalledApps: () -> List<InstalledApp>,
    private val commitments: EditorCommitmentStore,
    private val harderWaits: HarderWaitStore,
    private val now: () -> Long = System::currentTimeMillis,
    private val newId: () -> String = { UUID.randomUUID().toString() },
    private val ioDispatcher: CoroutineDispatcher = Dispatchers.IO,
    private val protectionClock: () -> AccessClockStamp = ProtectionClock::now,
    private val safety: () -> EditorSafety = { EditorSafety(false) },
    private val protectionStatus: StateFlow<ProtectionStatus> = MutableStateFlow(ProtectionStatus.UNKNOWN),
    private val loadPermissions: () -> TimerPermissions = { TimerPermissions() },
    private val livePathA: () -> Boolean = { false },
    private val requestEvaluation: () -> Unit = {},
    private val diagnostic: (String) -> Unit = {},
    /** Reads one of the user's own saved App Groups for a quick-start pre-fill; never enforcement. */
    private val loadGroup: suspend (String) -> AppGroup? = { null },
    /**
     * The active recovery freeze, if any. A recovery Timer must shield exactly the frozen
     * selection: the offer only shows a count, and a Timer committed with a different draft
     * would protect different apps and earn no recovery credit.
     */
    private val recoveryProtection: () -> StreakRecoveryProtection.BoundProfile? = { null },
) : ViewModel() {
    private val state = MutableStateFlow(TimerUiState(nowEpochMs = now()))
    val uiState: StateFlow<TimerUiState> = state.asStateFlow()
    private var latestRules: List<BlockRule> = emptyList()
    private var rulesJob: Job? = null
    private var appsJob: Job? = null
    private var ticker: Job? = null
    private var exitJob: Job? = null
    private var waitLedger: HarderWaitPolicy.Ledger? = null
    private var latestEditor: EditorCommitmentState? = null
    private var editorUnavailable = false
    private var permissions = TimerPermissions()
    private var permissionsJob: Job? = null
    private var armAttempt: TimerArmAttempt? = null
    private var clockReady = false
    private var permissionsCheckedAt: AccessClockStamp? = null
    private var checkingHealth = true
    private var lastDiagnostic: String? = null
    private var recoveryRefusedAt: AccessClockStamp? = null
    private var quickStartJob: Job? = null

    init {
        viewModelScope.launch {
            // The first OS boot-identity read opens /proc; finish it before any main-thread read.
            withContext(ioDispatcher) { protectionClock() }
            clockReady = true
            viewModelScope.launch { protectionStatus.collect { refreshClock() } }
            viewModelScope.launch {
                commitments.state.collect { snapshot ->
                    editorUnavailable = snapshot is StorageState.Unavailable
                    if (snapshot is StorageState.Ready) latestEditor = snapshot.value
                    refreshClock()
                }
            }
            viewModelScope.launch {
                harderWaits.state.collect { value ->
                    waitLedger = (value as? StorageState.Ready)?.value
                    refreshClock()
                }
            }
            retryRules()
            retryApps()
            refreshHealth()
        }
    }

    /** Special-access lookups run off main; the displayed check time still comes from the backend. */
    fun refreshHealth(force: Boolean = true) {
        if (!clockReady) return
        if (permissionsJob?.isActive == true) return
        if (!force) {
            val interval = if (state.value.arming is TimerArmingState.Armed) 10_000L else 1_000L
            val age = permissionsCheckedAt?.let { trustedElapsedMs(it, protectionClock()) }
            if (age != null && age < interval) return
        }
        if (force || permissionsCheckedAt == null) {
            checkingHealth = true
            refreshClock()
        }
        permissionsJob = viewModelScope.launch {
            permissions = try { withContext(ioDispatcher) { loadPermissions() } }
            catch (cancelled: CancellationException) { throw cancelled }
            catch (_: Exception) { TimerPermissions() }
            permissionsCheckedAt = protectionClock()
            checkingHealth = false
            refreshClock()
        }
    }

    fun retryRules() {
        if (rulesJob?.isActive == true) return
        state.update { it.copy(rulesLoaded = false, rulesError = null) }
        rulesJob = viewModelScope.launch {
            try {
                rulesStore.rulesOrError.collect { rules ->
                    latestRules = rules
                    refreshClock()
                    state.update { it.copy(rulesLoaded = true, rulesError = null) }
                }
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (_: Exception) {
                state.update { it.copy(rulesLoaded = false, rulesError = "Couldn't load timers. Refresh to try again.") }
            }
        }
    }

    fun retryApps() {
        if (appsJob?.isActive == true) return
        state.update { it.copy(appsState = InstalledAppsUiState.Loading, appsError = null) }
        appsJob = viewModelScope.launch {
            try {
                val apps = withContext(ioDispatcher) { loadInstalledApps() }
                state.update { it.copy(appsState = InstalledAppsUiState.Ready(apps)) }
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (_: Exception) {
                state.update { it.copy(appsError = "Couldn't load installed apps. Try again.",
                    appsState = InstalledAppsUiState.Error("Couldn't load installed apps. Try again.", ::retryApps)) }
            }
        }
    }

    /** The ticker stops with the screen; a fresh wall-clock read restores it on every return. */
    fun setVisible(visible: Boolean) {
        if (!visible) {
            ticker?.cancel()
            ticker = null
            releaseExitHold()
            if (state.value.exit?.phase != TimerExitPhase.WAITING) dismissExit()
            return
        }
        refreshClock()
        // Wake the detectors on arrival so the safety-floor prerequisite is
        // current. A floor that went stale since the last evaluation would
        // otherwise disable Begin the moment the sheet opens.
        requestEvaluation()
        refreshHealth()
        if (ticker?.isActive == true) return
        ticker = viewModelScope.launch {
            while (isActive) {
                delay(1000)
                refreshClock()
                refreshHealth(force = false)
            }
        }
    }

    fun refreshClock() {
        if (!clockReady) return
        val timestamp = now()
        val stamp = protectionClock()
        val sessions = anchoredTimerSessions(latestRules, latestEditor, stamp, timestamp)
        val first = sessions.firstOrNull()
        val attempt = if (first != null) {
            armAttempt?.takeIf { it.ruleId == first.id } ?: TimerArmAttempt(first.id, null, stamp)
        } else null
        armAttempt = attempt
        val status = protectionStatus.value
        val recoveryRefusal = recoveryRefusedAt?.let { refused ->
            val newer = status.observedAt?.let { trustedElapsedMs(refused, it) }?.let { it > 0 } == true
            if (newer) { recoveryRefusedAt = null; null }
            else timerStartFailureText("Resume protection first.")
        }
        val prerequisite = if (checkingHealth) "Checking protection…"
            else timerPrerequisiteFailure(status, permissions, livePathA(), stamp)?.let(::timerStartFailureText) ?: recoveryRefusal
        val arming = when {
            attempt == null && state.value.startErrorIsPrerequisite && prerequisite == null -> TimerArmingState.Idle
            attempt == null -> (state.value.arming as? TimerArmingState.Degraded)?.takeUnless { it.committed }
                ?: TimerArmingState.Idle
            editorUnavailable -> TimerArmingState.Degraded(attempt.ruleId, "Timer state is unavailable. Retry or check setup.", committed = true)
            else -> timerArmingState(attempt, protectionStatus.value, permissions, livePathA(), stamp)
        }
        val statusDiagnostic = "readiness=${status.readiness} pathA=${livePathA()} " +
            "accessibility=${permissions.accessibilityEnabled} usageAccess=${permissions.usageAccess} " +
            "overlay=${permissions.overlayGranted} " +
            "pathB=${status.detectors.pathB} startReady=${prerequisite == null} " +
            "reason=${prerequisite ?: "none"} arming=${arming.javaClass.simpleName}"
        if (statusDiagnostic != lastDiagnostic) {
            lastDiagnostic = statusDiagnostic
            diagnostic(statusDiagnostic)
        }
        if (arming is TimerArmingState.Armed) armAttempt = attempt?.copy(hadArmed = true, applyFailure = null)
        state.update { current ->
            val expired = current.sessions.any { old -> sessions.none { it.id == old.id } && latestRules.any { it.id == old.id && it.enabled } }
            val remaining = waitLedger?.pending?.let { HarderWaitPolicy().remainingMs(it, protectionClock()) }
            val exit = current.exit?.let { exit ->
                if (exit.phase == TimerExitPhase.WAITING && remaining == 0L) exit.copy(phase = TimerExitPhase.IDLE, waitRemainingMs = 0)
                else if (exit.phase == TimerExitPhase.WAITING) exit.copy(waitRemainingMs = remaining)
                else exit
            }
            current.copy(
                nowEpochMs = timestamp,
                sessions = sessions,
                exit = exit,
                arming = arming,
                startPrerequisite = prerequisite,
                error = if (current.startErrorIsPrerequisite) prerequisite else current.error,
                startErrorIsPrerequisite = current.startErrorIsPrerequisite && prerequisite != null,
                message = if (expired && sessions.isEmpty()) {
                    "Timer finished. Other rules may still apply."
                } else {
                    current.message
                },
            )
        }
    }

    fun selectApps(picked: List<InstalledApp>) {
        if (!state.value.canEdit) return
        val visible = (state.value.appsState as? InstalledAppsUiState.Ready)
            ?.apps?.map { it.packageName }?.toSet() ?: return
        quickStartJob?.cancel() // The user's own pick always wins over a pending pre-fill.
        state.update { current ->
            val preserved = current.draft.apps.filter { it.packageName !in visible }
            val chosen = picked.filter { it.packageName in visible }
                .map { AppRef(it.packageName, it.label) }
            current.copy(draft = current.draft.copy(apps = (preserved + chosen).toSet()), error = null,
                startErrorIsPrerequisite = false, draftNote = null)
        }
    }

    fun clearApps() {
        if (!state.value.canEdit) return
        quickStartJob?.cancel()
        state.update { it.copy(draft = it.draft.copy(apps = emptySet()), draftNote = null) }
    }

    /**
     * Quick Settings tile / launcher shortcut entry (3.2). Pre-fills the draft's apps from one
     * of the user's own saved App Groups and nothing else: no save, no start, no duration or
     * break-level change, and nothing at all while a Timer is running. Begin stays the user's
     * explicit confirmation and runs the same preflight and editor transaction as a manual
     * start, so every refusal shows the existing copy.
     */
    fun prepareQuickStart(request: FocusQuickStart) {
        val groupId = request.groupId ?: return
        quickStartJob?.cancel()
        quickStartJob = viewModelScope.launch {
            val group = try { loadGroup(groupId) }
                catch (cancelled: CancellationException) { throw cancelled }
                catch (_: Exception) { null }
            // Same source as the picker: only apps installed and launchable now can rest.
            val ready = state.first {
                (it.rulesLoaded || it.rulesError != null) && it.appsState !is InstalledAppsUiState.Loading
            }
            if (!ready.canEdit) return@launch
            if (group == null) {
                state.update { it.copy(draftNote = "That group is no longer saved. Choose what rests.") }
                return@launch
            }
            val name = quickStartGroupName(group.name)
            val installed = (ready.appsState as? InstalledAppsUiState.Ready)?.apps?.associateBy { it.packageName }
            if (installed == null) {
                state.update { it.copy(draftNote = "Couldn't load the apps in “$name”. Choose what rests.") }
                return@launch
            }
            val chosen = group.apps.mapNotNull { installed[it.packageName] }
                .distinctBy { it.packageName }.map { AppRef(it.packageName, it.label) }.toSet()
            val missing = group.apps.map { it.packageName }.toSet().size - chosen.size
            state.update { current ->
                if (!current.canEdit) return@update current
                if (chosen.isEmpty()) {
                    current.copy(draftNote = "None of the apps in “$name” are installed. Choose what rests.")
                } else {
                    current.copy(
                        draft = current.draft.copy(apps = chosen),
                        error = null,
                        startErrorIsPrerequisite = false,
                        draftNote = "From your “$name” group" +
                            (if (missing > 0) " · $missing not installed" else "") + ". Review, then Begin.",
                    )
                }
            }
        }
    }

    fun selectDuration(minutes: Int) {
        if (!state.value.canEdit || minutes !in timerDurationChoices) return
        if (state.value.draft.pomodoro) return
        state.update { it.copy(draft = it.draft.copy(durationMinutes = minutes, presetId = null)) }
    }

    fun selectPreset(id: String) {
        if (!state.value.canEdit) return
        val preset = timerPresets.firstOrNull { it.id == id } ?: return
        state.update {
            // A preset is one plain Timer: choosing one leaves Pomodoro mode.
            it.copy(draft = it.draft.copy(durationMinutes = preset.minutes, presetId = preset.id,
                pomodoro = false, longRestMinutes = null, longRestEvery = null))
        }
    }

    fun selectBreakLevel(level: BreakLevel) {
        if (state.value.canEdit) state.update { it.copy(draft = it.draft.copy(breakLevel = level)) }
    }

    /** F01: switch between one plain Timer and a repeated focus/rest chain. */
    fun selectPomodoro(enabled: Boolean) {
        if (!state.value.canEdit) return
        state.update {
            it.copy(draft = it.draft.copy(pomodoro = enabled,
                presetId = if (enabled) null else it.draft.presetId,
                longRestMinutes = if (enabled) it.draft.longRestMinutes else null,
                longRestEvery = if (enabled) it.draft.longRestEvery else null))
        }
    }

    fun selectFocusMinutes(minutes: Int) {
        if (!state.value.canEdit || !state.value.draft.pomodoro || minutes !in PomodoroPlan.focusChoices) return
        state.update { it.copy(draft = it.draft.copy(focusMinutes = minutes)) }
    }

    fun selectRestMinutes(minutes: Int) {
        if (!state.value.canEdit || !state.value.draft.pomodoro ||
            minutes !in PomodoroPlan.MIN_REST_MINUTES..PomodoroPlan.MAX_REST_MINUTES) return
        state.update { current ->
            val long = current.draft.longRestMinutes?.coerceAtLeast(minutes)
            current.copy(draft = current.draft.copy(restMinutes = minutes, longRestMinutes = long))
        }
    }

    fun selectRounds(rounds: Int) {
        if (!state.value.canEdit || !state.value.draft.pomodoro || rounds !in PomodoroPlan.roundChoices) return
        state.update { current ->
            val draft = current.draft
            val longSet = draft.longRestMinutes != null
            // An interval that no longer fits the round count is dropped; a long rest without a
            // valid interval would leave an invalid plan that cannot be cleared once rounds ≤ 2.
            val every = draft.longRestEvery?.takeIf { it in 2 until rounds } ?: 2.takeIf { longSet && rounds > 2 }
            current.copy(draft = draft.copy(rounds = rounds, longRestEvery = every,
                longRestMinutes = if (every == null) null else draft.longRestMinutes))
        }
    }

    /** Optional long rest; both long-rest fields are set together or not at all (§2). */
    fun selectLongRest(enabled: Boolean) {
        if (!state.value.canEdit || !state.value.draft.pomodoro) return
        state.update { current ->
            val draft = current.draft
            val every = 2.takeIf { draft.rounds > 2 }
            val updated = if (enabled && every != null) draft.copy(
                longRestMinutes = draft.restMinutes.coerceAtLeast(15).coerceIn(
                    PomodoroPlan.MIN_LONG_REST_MINUTES, PomodoroPlan.MAX_LONG_REST_MINUTES),
                longRestEvery = every,
            ) else draft.copy(longRestMinutes = null, longRestEvery = null)
            current.copy(draft = updated)
        }
    }

    fun selectLongRestMinutes(minutes: Int) {
        if (!state.value.canEdit || state.value.draft.longRestMinutes == null) return
        val draft = state.value.draft
        if (minutes !in PomodoroPlan.MIN_LONG_REST_MINUTES..PomodoroPlan.MAX_LONG_REST_MINUTES ||
            minutes < draft.restMinutes) return
        state.update { it.copy(draft = it.draft.copy(longRestMinutes = minutes)) }
    }

    fun selectLongRestEvery(every: Int) {
        if (!state.value.canEdit || state.value.draft.longRestMinutes == null) return
        if (every !in 2 until state.value.draft.rounds) return
        state.update { it.copy(draft = it.draft.copy(longRestEvery = every)) }
    }

    /**
     * Flip the selection's meaning without dropping it: the picked apps become the ones kept
     * available. Same rule as the rule editor, and only while the draft is editable.
     */
    fun selectAllowListMode(allowListMode: Boolean) {
        if (!state.value.canEdit) return
        state.update { it.copy(draft = it.draft.copy(allowListMode = allowListMode)) }
    }

    fun start() {
        if (!clockReady || !state.value.canStart) return
        // A bound recovery challenge owns the selection: the committed Timer must shield the
        // frozen apps (and mode), not whatever draft the picker happened to hold. The
        // per-session grant in history remains the backstop if this is bypassed.
        val freeze = recoveryProtection()
        val draft = if (freeze == null || freeze.isEmpty) {
            state.value.draft.copy(apps = state.value.draft.apps.toSet())
        } else {
            state.value.draft.copy(
                apps = freeze.packageNames.map { AppRef(it) }.toSet(),
                allowListMode = freeze.allowListMode,
            )
        }
        state.update { it.copy(busy = true, error = null, startErrorIsPrerequisite = false, message = null) }
        viewModelScope.launch {
            try {
                permissions = withContext(ioDispatcher) { loadPermissions() }
                permissionsCheckedAt = protectionClock()
                val freshSafety = withContext(ioDispatcher) { safety() }
                val stamp = protectionClock()
                val unavailable = timerPrerequisiteFailure(protectionStatus.value, permissions, livePathA(), stamp)
                    ?: if (!freshSafety.resolved) "Calling or Home safety could not be checked. Retry before starting protection." else null
                if (unavailable != null) {
                    diagnostic("start refused: $unavailable")
                    val reason = timerStartFailureText(unavailable)
                    state.update { it.copy(arming = TimerArmingState.Degraded(null, reason, committed = false),
                        error = reason, startErrorIsPrerequisite = true, startPrerequisite = reason) }
                    return@launch
                }
                val timestamp = now()
                val rule = timerRule(draft, timestamp, newId())
                val result = commitments.commitTimer(rule, stamp, freshSafety)
                if (result is TimerStartResult.Applying) {
                    armAttempt = TimerArmAttempt(rule.id, result.acceptedAt, protectionClock())
                    state.update { it.copy(arming = TimerArmingState.Applying(rule.id)) }
                    if (latestRules.none { it.id == rule.id }) latestRules = latestRules + rule
                    wakeProtection()
                    refreshClock()
                } else {
                    diagnostic("start refused by editor")
                    latestRules = rulesStore.rulesOrError.first()
                    refreshClock()
                    val rejection = (result as TimerStartResult.Rejected).reason
                    val reason = timerStartFailureText(rejection)
                    // The legacy backend reason identifies display provenance only. No
                    // mutation/permission decision depends on parsing an error string.
                    val prerequisiteRejection = rejection == "Resume protection first."
                    if (prerequisiteRejection) recoveryRefusedAt = protectionClock()
                    state.update { it.copy(error = reason, startErrorIsPrerequisite = prerequisiteRejection,
                        startPrerequisite = if (prerequisiteRejection) reason else it.startPrerequisite,
                        arming = if (it.sessions.isEmpty()) TimerArmingState.Degraded(null, reason, committed = false) else it.arming) }
                }
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (_: Exception) {
                state.update { it.copy(arming = TimerArmingState.Degraded(null, "The Timer could not be saved. Your selection is kept here.", committed = false),
                    error = "Couldn't start the timer. Your selection is saved here; try again.", startErrorIsPrerequisite = false) }
            } finally {
                state.update { it.copy(busy = false) }
            }
        }
    }

    /** Re-check prerequisites only. The user must explicitly press Begin after recovery. */
    fun retryStartProtection() {
        if (state.value.busy || state.value.sessions.isNotEmpty()) return
        state.update { it.copy(error = null, startErrorIsPrerequisite = false, arming = TimerArmingState.Idle) }
        wakeProtection()
        refreshHealth()
    }

    /** Re-check the same desired Timer. No save, new ID or new duration is created here. */
    fun retryArming() {
        if (state.value.busy) return
        val rule = state.value.sessions.firstOrNull() ?: return
        state.update { it.copy(busy = true) }
        viewModelScope.launch {
            try {
                permissions = withContext(ioDispatcher) { loadPermissions() }
                permissionsCheckedAt = protectionClock()
                val stamp = protectionClock()
                armAttempt = TimerArmAttempt(rule.id, armAttempt?.takeIf { it.ruleId == rule.id }?.committedAt, stamp)
                wakeProtection()
                refreshClock()
            } catch (cancelled: CancellationException) { throw cancelled }
            catch (_: Exception) {
                state.update { it.copy(arming = TimerArmingState.Degraded(rule.id, "Couldn't check protection. The saved end time is unchanged.", committed = true)) }
            } finally { state.update { it.copy(busy = false) } }
        }
    }

    private fun wakeProtection() {
        try { requestEvaluation() }
        catch (cancelled: CancellationException) { throw cancelled }
        catch (_: Exception) {
            armAttempt = armAttempt?.copy(applyFailure = "Couldn't request protection. The Timer is saved with its original end time. Retry or check setup.")
        }
    }

    fun cancelSession(ruleId: String) {
        val current = state.value
        if (current.busy || current.rulesError != null || !current.rulesLoaded) return
        val displayed = current.sessions.firstOrNull { it.id == ruleId } ?: return
        if (!canCancelTimer(displayed)) return
        state.update { it.copy(busy = true, error = null, message = null) }
        viewModelScope.launch {
            try {
                val timestamp = now()
                // Strength and activity are checked in the same transaction as deletion.
                // Another writer cannot upgrade the session between our check and removal.
                if (rulesStore.cancelEasySession(ruleId, timestamp)) {
                    com.flint.peakfocus.core.history.FocusHistoryBridge.noteEndRoute(ruleId, "cancel", timestamp)
                    latestRules = latestRules.filterNot { it.id == ruleId }
                    state.update { it.copy(message = "Timer cancelled. Other rules may still apply.") }
                } else {
                    latestRules = rulesStore.rulesOrError.first()
                    val stillActive = anchoredTimerSessions(latestRules, latestEditor, protectionClock(), now()).any { it.id == ruleId }
                    state.update {
                        if (stillActive) it.copy(error = "This timer cannot be ended early.")
                        else it.copy(message = "This timer is no longer active.")
                    }
                }
                refreshClock()
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (_: Exception) {
                state.update { it.copy(error = "Couldn't cancel the timer. It may still be active; try again.") }
            } finally {
                state.update { it.copy(busy = false) }
            }
        }
    }

    fun dismissFeedback() {
        state.update { it.copy(error = null, message = null) }
    }

    fun requestExit(ruleId: String) {
        val current = state.value
        if (current.busy || current.exit != null || !current.rulesLoaded || current.rulesError != null) return
        val expected = current.sessions.firstOrNull { it.id == ruleId && canEndNativeTimer(it) } ?: return
        state.update { it.copy(busy = true, error = null, message = null) }
        viewModelScope.launch {
            try {
                when (val result = commitments.request(EditorChange("End ${expected.name}", deleteIds = setOf(expected.id), timerExit = true), protectionClock(), EditorSafety(true))) {
                    is EditorCommitResult.Preview -> state.update { it.copy(exit = TimerExitConfirmation(result.pending.expected.rules.single(), operationId = result.pending.id)) }
                    is EditorCommitResult.Waiting -> state.update { it.copy(exit = TimerExitConfirmation(result.pending.expected.rules.single(), TimerExitPhase.WAITING, operationId = result.pending.id, waitRemainingMs = result.remainingMs)) }
                    is EditorCommitResult.Rejected -> state.update { it.copy(error = result.reason) }
                    is EditorCommitResult.Applied -> Unit
                }
            } catch (cancelled: CancellationException) { throw cancelled }
            catch (_: Exception) { state.update { it.copy(error = "Couldn't prepare the exit. Your Timer is still active.") } }
            finally { state.update { it.copy(busy = false) } }
        }
    }

    /** Returns ownership of this hold; a second pointer/action must not reset an existing hold. */
    fun beginExitHold(): Boolean {
        val current = state.value
        val confirmation = current.exit ?: return false
        if (confirmation.phase != TimerExitPhase.IDLE || current.busy || current.rulesError != null) return false
        state.update { it.copy(exit = confirmation.copy(phase = TimerExitPhase.HOLDING)) }
        exitJob = viewModelScope.launch {
            // Coroutine delays use monotonic time, independent of changes to the wall clock.
            for (step in 1..40) {
                delay(TIMER_EXIT_HOLD_MS / 40)
                if (state.value.exit?.expected != confirmation.expected) return@launch
                state.update { it.copy(exit = confirmation.copy(phase = TimerExitPhase.HOLDING, progress = step / 40f)) }
            }
            state.update { it.copy(exit = confirmation.copy(phase = TimerExitPhase.FINISHING, progress = 1f)) }
            delay(TIMER_EXIT_FINISH_MS)
            state.update { it.copy(exit = confirmation.copy(phase = TimerExitPhase.SETTLING, progress = 1f)) }
            delay(TIMER_EXIT_CALLBACK_MS)
            commitTimerExit(confirmation)
        }
        return true
    }

    /** Release or gesture cancellation before the threshold resets progress without a write. */
    fun releaseExitHold() {
        val confirmation = state.value.exit ?: return
        if (confirmation.phase != TimerExitPhase.HOLDING) return
        exitJob?.cancel()
        exitJob = null
        state.update { it.copy(exit = confirmation.copy(phase = TimerExitPhase.IDLE, progress = 0f)) }
    }

    fun dismissExit() {
        if (state.value.exit?.canDismiss != true) return
        val operationId = state.value.exit?.operationId
        exitJob?.cancel()
        exitJob = null
        state.update { it.copy(exit = null) }
        if (operationId != null) viewModelScope.launch { runCatching { commitments.cancel(operationId) } }
    }

    private suspend fun commitTimerExit(confirmation: TimerExitConfirmation) {
        val expected = confirmation.expected
        state.update {
            it.copy(busy = true, exit = TimerExitConfirmation(expected, TimerExitPhase.SAVING, 1f), error = null)
        }
        try {
            val timestamp = now()
            val result = confirmation.operationId?.let { commitments.confirm(it, protectionClock(), EditorSafety(true)) }
            if (result is EditorCommitResult.Applied) {
                com.flint.peakfocus.core.history.FocusHistoryBridge.noteEndRoute(expected.id, "hold_to_end", timestamp)
                latestRules = latestRules.filterNot { it.id == expected.id }
                state.update { it.copy(exit = null, message = "Timer ended. Other rules may still apply.") }
            } else {
                latestRules = rulesStore.rulesOrError.first()
                state.update {
                    it.copy(exit = null, error = (result as? EditorCommitResult.Rejected)?.reason ?: "This timer changed or is still waiting. Review its current state before ending it.")
                }
            }
            refreshClock()
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (_: Exception) {
            state.update {
                it.copy(exit = null, error = "Couldn't end the timer. It may still be active; check it before trying again.")
            }
        } finally {
            state.update { it.copy(busy = false) }
        }
    }

    companion object {
        fun factory(context: Context): ViewModelProvider.Factory {
            val appContext = context.applicationContext
            return object : ViewModelProvider.Factory {
                @Suppress("UNCHECKED_CAST")
                override fun <T : ViewModel> create(modelClass: Class<T>): T = TimerViewModel(
                    rulesStore = FlintPreferences.blockRules(appContext),
                    loadInstalledApps = InstalledAppsSource(appContext)::loadLaunchable,
                    commitments = FlintPreferences.editorCommitments(appContext),
                    harderWaits = FlintPreferences.harderWait(appContext),
                    safety = { loadEditorSafety(appContext) },
                    protectionStatus = ProtectionStatusHub.status,
                    loadPermissions = {
                        TimerPermissions(AccessibilityPermission.isEnabled(appContext,
                            "com.flint.peakfocus.blocking.accessibility.FlintAccessibilityService"),
                            UsageAccess.isGranted(appContext),
                            OverlayPermission.isGranted(appContext))
                    },
                    livePathA = { EnforcementSignals.detectors.pathAConnected },
                    requestEvaluation = { EnforcementSignals.detectors.requestEvaluation() },
                    diagnostic = { message ->
                        if (appContext.applicationInfo.flags and ApplicationInfo.FLAG_DEBUGGABLE != 0)
                            Log.d("FlintTimer", message)
                    },
                    loadGroup = { id ->
                        FlintPreferences.groups(appContext).groupsState.readyValues(throwOnUnavailable = true)
                            .first().firstOrNull { it.id == id }
                    },
                    recoveryProtection = {
                        val today = java.time.Instant.ofEpochMilli(System.currentTimeMillis())
                            .atZone(java.time.ZoneId.systemDefault()).toLocalDate()
                        FocusHistoryBridge.activeRecoveryProtection(appContext, today)
                    },
                ) as T
            }
        }
    }
}
