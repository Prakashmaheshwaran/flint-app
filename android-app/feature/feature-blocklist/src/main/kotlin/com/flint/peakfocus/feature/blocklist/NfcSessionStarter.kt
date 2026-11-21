package com.flint.peakfocus.feature.blocklist

import android.content.Context
import com.flint.peakfocus.blocking.overlay.ProtectionStatus
import com.flint.peakfocus.blocking.overlay.ProtectionStatusHub
import com.flint.peakfocus.core.datastore.CONTRACT_TIMER_ID_PREFIX
import com.flint.peakfocus.core.datastore.EditorCommitmentStore
import com.flint.peakfocus.core.datastore.EditorSafety
import com.flint.peakfocus.core.datastore.FlintPreferences
import com.flint.peakfocus.core.datastore.ProtectionClock
import com.flint.peakfocus.core.datastore.TimerStartResult
import com.flint.peakfocus.core.model.AccessClockStamp
import com.flint.peakfocus.core.model.AppGroup
import com.flint.peakfocus.core.model.BlockRule
import com.flint.peakfocus.core.model.BlockTargets
import com.flint.peakfocus.core.model.BreakLevel
import com.flint.peakfocus.core.model.EnforcementSignals
import com.flint.peakfocus.core.nfc.NfcBreakLevel
import com.flint.peakfocus.core.nfc.NfcSessionStartPort
import com.flint.peakfocus.core.nfc.NfcStartResult
import com.flint.peakfocus.core.nfc.NfcTagRegistration
import com.flint.peakfocus.permissions.AccessibilityPermission
import com.flint.peakfocus.permissions.UsageAccess
import kotlinx.coroutines.flow.StateFlow
import java.util.UUID

/**
 * S3: the single bridge from an NFC tag into the session engine.
 *
 * It performs exactly the steps [TimerViewModel.start] performs before a manual start —
 * `safety()` for a fresh [EditorSafety], the same `timerPrerequisiteFailure` gate, the same
 * `commitments.commitTimer(rule, stamp, safety)` — so NFC inherits Harder-wait accounting,
 * safety exclusions and rejection reasons instead of re-implementing them.
 *
 * Start-only: there is no stop/disable/delete operation here, by design.
 */
class NfcSessionStarter internal constructor(
    private val commitments: EditorCommitmentStore,
    private val protectionStatus: StateFlow<ProtectionStatus>,
    private val loadPermissions: () -> TimerPermissions,
    private val livePathA: () -> Boolean,
    private val safety: () -> EditorSafety,
    private val now: () -> Long = System::currentTimeMillis,
    private val newId: () -> String = { UUID.randomUUID().toString() },
    private val protectionClock: () -> AccessClockStamp = ProtectionClock::now,
    /** D-07: cosmetic session→group context, written only after a successful commit. */
    private val contextRecorder: suspend (sessionId: String, groupId: String) -> Unit = { _, _ -> },
    private val diagnostic: (String) -> Unit = {},
) : NfcSessionStartPort {

    override suspend fun start(group: AppGroup, registration: NfcTagRegistration): NfcStartResult {
        // Same fresh-safety read the Timer does immediately before committing.
        val freshSafety = safety()
        val stamp = protectionClock()

        val unavailable = timerPrerequisiteFailure(
            protectionStatus.value,
            loadPermissions(),
            livePathA(),
            stamp,
        ) ?: if (!freshSafety.resolved) {
            "Calling or Home safety could not be checked. Retry before starting protection."
        } else {
            null
        }
        if (unavailable != null) return NfcStartResult.Refused(timerStartFailureText(unavailable))

        val rule = nfcSessionRule(registration, group, now(), newId())

        return when (val result = commitments.commitTimer(rule, stamp, freshSafety)) {
            is TimerStartResult.Applying -> {
                // The session is already committed. Context is cosmetic: a failure here must not
                // report failure, roll back, or touch protection — the UI simply shows the alias.
                try {
                    contextRecorder(rule.id, group.id)
                } catch (cancelled: kotlin.coroutines.cancellation.CancellationException) {
                    throw cancelled
                } catch (e: Exception) {
                    diagnostic("nfc context not recorded: ${e.javaClass.simpleName}")
                }
                NfcStartResult.Started
            }
            is TimerStartResult.Rejected -> NfcStartResult.Refused(timerStartFailureText(result.reason))
        }
    }

    companion object {
        /** Wired with the same collaborators `TimerViewModel.factory` uses. */
        fun create(context: Context): NfcSessionStarter {
            val appContext = context.applicationContext
            return NfcSessionStarter(
                commitments = FlintPreferences.editorCommitments(appContext),
                protectionStatus = ProtectionStatusHub.status,
                loadPermissions = {
                    TimerPermissions(
                        AccessibilityPermission.isEnabled(
                            appContext,
                            "com.flint.peakfocus.blocking.accessibility.FlintAccessibilityService",
                        ),
                        UsageAccess.isGranted(appContext),
                    )
                },
                livePathA = { EnforcementSignals.detectors.pathAConnected },
                safety = { loadEditorSafety(appContext) },
                contextRecorder = { sessionId, groupId ->
                    FlintPreferences.nfcSessionContext(appContext).put(sessionId, groupId)
                },
                diagnostic = { message ->
                    if (appContext.applicationInfo.flags and android.content.pm.ApplicationInfo.FLAG_DEBUGGABLE != 0) {
                        android.util.Log.d("FlintNfc", message)
                    }
                },
            )
        }
    }
}

/**
 * An ordinary timer session, shaped exactly like `timerRule(...)`: the engine must not be able to
 * tell an NFC-started session from a manually started one.
 */
internal fun nfcSessionRule(
    registration: NfcTagRegistration,
    group: AppGroup,
    nowEpochMs: Long,
    uniqueId: String,
): BlockRule {
    require(registration.durationMinutes in NfcTagRegistration.MIN_DURATION_MINUTES..NfcTagRegistration.MAX_DURATION_MINUTES)
    require(nowEpochMs <= Long.MAX_VALUE - registration.durationMinutes * 60_000L)
    require(uniqueId.isNotBlank())
    require(group.apps.isNotEmpty() || group.domains.isNotEmpty())

    return BlockRule(
        // Same shape as the Timer: start instant + unique suffix, so `session-` rules sort/expire
        // identically and `requireFiniteSession` accepts them.
        id = CONTRACT_TIMER_ID_PREFIX + "$nowEpochMs-$uniqueId",
        name = registration.alias,
        targets = BlockTargets(
            apps = group.apps,
            domains = group.domains,
            allowListMode = false,
        ),
        breakLevel = when (registration.breakLevel) {
            NfcBreakLevel.EASY -> BreakLevel.EASY
            NfcBreakLevel.HARDER -> BreakLevel.HARDER
        },
        expiresAtEpochMs = nowEpochMs + registration.durationMinutes * 60_000L,
    )
}
