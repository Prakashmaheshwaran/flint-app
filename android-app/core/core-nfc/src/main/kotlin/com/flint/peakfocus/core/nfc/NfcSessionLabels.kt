package com.flint.peakfocus.core.nfc

/** Primary label plus optional secondary context for an NFC-started session. */
data class NfcSessionLabels(val primary: String, val secondary: String?) {
    /** Presentation string for the secondary line; null means "show the alias alone". */
    val secondaryText: String? get() = secondary?.let { "App group: $it" }
}

/**
 * D-07 dual naming: the tag alias is primary, the *current* app-group name is secondary.
 *
 * The group is resolved by id at display time, so renames are reflected and a deleted/unknown
 * group simply drops the secondary line. Nothing here reads apps, domains or timestamps, and
 * nothing mutates a session — it is a pure projection.
 */
object NfcSessionDisplay {

    /**
     * @param alias the persisted session name (the NFC registration alias)
     * @param groupId the side-table value, or null for non-NFC sessions and missing context
     * @param groupName lookup of the *current* group name by id (null when it no longer exists)
     */
    fun labels(
        alias: String,
        groupId: String?,
        groupName: (String) -> String?,
    ): NfcSessionLabels {
        val primary = alias.ifBlank { "Focus" }
        val name = groupId?.let(groupName)?.takeIf { it.isNotBlank() }
        return NfcSessionLabels(primary = primary, secondary = name)
    }
}
