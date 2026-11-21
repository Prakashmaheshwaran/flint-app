package com.flint.peakfocus.core.nfc

import com.flint.peakfocus.core.model.AppGroup
import kotlin.coroutines.cancellation.CancellationException

/** What the platform session layer reports back. */
sealed interface NfcStartResult {
    data object Started : NfcStartResult
    data class Refused(val message: String) : NfcStartResult
}

/**
 * The only way NFC reaches the session engine.
 *
 * Implemented by the platform/composition layer on top of the existing Timer safety + commitment
 * pathway (`EditorSafety`, prerequisite gate, `commitments.commitTimer`). There is deliberately
 * **no** stop, disable, downgrade or delete operation: start-only is a property of the type, not of
 * a code review.
 */
interface NfcSessionStartPort {
    suspend fun start(group: AppGroup, registration: NfcTagRegistration): NfcStartResult
}

sealed interface NfcTriggerOutcome {
    data class Started(val alias: String) : NfcTriggerOutcome
    data object NoOpUnknown : NfcTriggerOutcome
    data object NoOpDisabled : NfcTriggerOutcome
    data object NoOpDeletedTarget : NfcTriggerOutcome
    data object NoOpAmbiguousTarget : NfcTriggerOutcome
    data object RefusedEmptySelection : NfcTriggerOutcome
    data object RefusedMalformed : NfcTriggerOutcome
    data object RefusedDuplicateTap : NfcTriggerOutcome
    data class Refused(val message: String) : NfcTriggerOutcome
}

/** User-facing text. No outcome is silent; "nothing happened" is always explained. */
fun NfcTriggerOutcome.message(): String = when (this) {
    is NfcTriggerOutcome.Started -> "Started \"$alias\"."
    is NfcTriggerOutcome.NoOpUnknown -> "This sticker isn't registered on this device."
    is NfcTriggerOutcome.NoOpDisabled -> "This tag is turned off. Enable it in NFC tags."
    is NfcTriggerOutcome.NoOpDeletedTarget ->
        "This tag points to a selection that no longer exists. Reassign or remove it."
    is NfcTriggerOutcome.NoOpAmbiguousTarget ->
        "Two selections share an identifier, so this tag can't run safely. Delete the duplicate."
    is NfcTriggerOutcome.RefusedEmptySelection -> "This tag's selection has no apps."
    is NfcTriggerOutcome.RefusedMalformed -> "Not a Flint tag."
    is NfcTriggerOutcome.RefusedDuplicateTap -> "This tap was already handled."
    is NfcTriggerOutcome.Refused -> message
}

/**
 * Tag -> session orchestration.
 *
 * Order is normative and tested:
 *   decode -> debounce -> lookup -> enabled -> target resolution (0 / 1 / many)
 *   -> non-empty selection -> existing session pathway
 *
 * Nothing here mutates the engine directly; the only effect is a call to [NfcSessionStartPort],
 * which the platform implements with the Timer's own safety/commitment code.
 */
class NfcTriggerCoordinator(
    private val registry: NfcTagRegistry,
    private val groups: suspend () -> List<AppGroup>,
    private val session: NfcSessionStartPort,
    private val debounceMs: Long = 2_000L,
    private val nowMs: () -> Long = { System.currentTimeMillis() },
) {

    private val lastTapAt = HashMap<String, Long>()

    /**
     * Tokens currently being evaluated.
     *
     * The decision suspends on storage and on the engine, so two callbacks for the same sticker can
     * both pass the debounce check before either records it. This set makes "evaluate this token"
     * exclusive without changing the debounce contract: the second concurrent tap is refused, and
     * the window is still recorded only when a start is attempted.
     */
    private val inFlight = HashSet<String>()

    suspend fun onTagPayload(payload: ByteArray?): NfcTriggerOutcome {
        val decoded = NfcPayload.decode(payload)
        if (decoded !is NfcPayloadResult.FlintTag) return NfcTriggerOutcome.RefusedMalformed

        val key = NfcPayload.hex(decoded.token)
        if (!reserve(key)) return NfcTriggerOutcome.RefusedDuplicateTap
        return try {
            evaluate(key, nowMs())
        } finally {
            release(key)
        }
    }

    private fun reserve(key: String): Boolean = synchronized(inFlight) { inFlight.add(key) }

    private fun release(key: String) {
        synchronized(inFlight) { inFlight.remove(key) }
    }

    private suspend fun evaluate(key: String, now: Long): NfcTriggerOutcome {
        val last = lastTapAt[key]
        if (last != null && now - last < debounceMs) return NfcTriggerOutcome.RefusedDuplicateTap

        val registration = registry.get(key) ?: return NfcTriggerOutcome.NoOpUnknown
        if (!registration.enabled) return NfcTriggerOutcome.NoOpDisabled

        when (val resolution = NfcTargetResolver.resolve(groups(), registration.targetId)) {
            NfcTargetResolution.Deleted -> return NfcTriggerOutcome.NoOpDeletedTarget
            NfcTargetResolution.Ambiguous -> return NfcTriggerOutcome.NoOpAmbiguousTarget
            is NfcTargetResolution.Single -> {
                val group = resolution.group
                // The commitment engine requires apps (`require(apps.isNotEmpty())`). A
                // websites-only group is a legal saved selection but cannot start a timer, so
                // refuse it here instead of letting the engine throw.
                if (group.apps.isEmpty()) {
                    return NfcTriggerOutcome.RefusedEmptySelection
                }
                // Record before starting: a refused start still counts as an attempt, so holding
                // the phone against the tag cannot hammer the safety gate.
                lastTapAt[key] = now
                // The engine refuses by throwing for contract violations (require/check). Treat
                // any such failure as a refusal - never as success.
                val result = try {
                    session.start(group, registration)
                } catch (cancelled: CancellationException) {
                    throw cancelled
                } catch (e: Exception) {
                    NfcStartResult.Refused("Couldn't start the session. Nothing was changed.")
                }
                return when (result) {
                    is NfcStartResult.Started -> NfcTriggerOutcome.Started(registration.alias)
                    is NfcStartResult.Refused -> NfcTriggerOutcome.Refused(result.message)
                }
            }
        }
    }
}
