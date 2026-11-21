package com.flint.peakfocus.core.nfc

import com.flint.peakfocus.core.model.AppGroup

/** Result of matching a registration's `targetId` against the live saved selections. */
sealed interface NfcTargetResolution {
    data class Single(val group: AppGroup) : NfcTargetResolution
    data object Deleted : NfcTargetResolution
    data object Ambiguous : NfcTargetResolution
}

/**
 * Count-based resolution (D-20). Never `first { }`: with duplicate ids, first-match would silently
 * bind a tag to whichever group happened to be ordered first.
 */
object NfcTargetResolver {

    fun resolve(groups: List<AppGroup>, targetId: String): NfcTargetResolution {
        if (targetId.isBlank()) return NfcTargetResolution.Deleted
        val matches = groups.filter { it.id == targetId }
        return when (matches.size) {
            0 -> NfcTargetResolution.Deleted
            1 -> NfcTargetResolution.Single(matches.single())
            else -> NfcTargetResolution.Ambiguous
        }
    }

    /** Registration / reassignment gate: refuse a target that is missing or not unique. */
    fun checkRegistrationTarget(groups: List<AppGroup>, targetId: String): NfcTargetRegistrationError? =
        when (resolve(groups, targetId)) {
            NfcTargetResolution.Deleted -> NfcTargetRegistrationError.TARGET_MISSING
            NfcTargetResolution.Ambiguous -> NfcTargetRegistrationError.TARGET_AMBIGUOUS
            is NfcTargetResolution.Single -> null
        }
}

enum class NfcTargetRegistrationError { TARGET_MISSING, TARGET_AMBIGUOUS }
