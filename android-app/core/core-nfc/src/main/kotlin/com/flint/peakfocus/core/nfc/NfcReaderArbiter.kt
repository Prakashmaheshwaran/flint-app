package com.flint.peakfocus.core.nfc

/**
 * Reference-counted owner of Android reader mode.
 *
 * `NfcAdapter.enableReaderMode` is per-Activity and single-slot: a second enable silently replaces
 * the first callback, and a `disableReaderMode` from the wrong owner kills a reader somebody else
 * is still using. Two surfaces legitimately want the reader at different times (the app-wide
 * foreground trigger and the NFC screen's explicit scan), and their Compose effects can be
 * disposed and started in either order during a screen transition.
 *
 * This arbiter makes that ordering irrelevant: the reader is on while at least one owner is
 * registered and NFC is available, and off otherwise. A stale disable from an owner that is not
 * registered cannot turn off a reader another owner still holds.
 *
 * Pure: it returns commands, the binding applies them.
 */
class NfcReaderArbiter {

    private val owners = LinkedHashSet<String>()
    private var enabled = false

    val isActive: Boolean get() = enabled
    val activeOwners: List<String> get() = owners.toList()

    /** @return the commands the binding must apply. */
    fun enable(owner: String, availability: NfcAvailability): List<NfcReaderCommand> {
        owners += owner
        return if (!enabled && availability is NfcAvailability.Available) {
            enabled = true
            listOf(NfcReaderCommand.EnableReaderMode)
        } else {
            emptyList()
        }
    }

    /** @return a disable command only when this was the last owner. */
    fun disable(owner: String): List<NfcReaderCommand> {
        owners -= owner
        if (owners.isNotEmpty() || !enabled) return emptyList()
        enabled = false
        return listOf(NfcReaderCommand.DisableReaderMode)
    }

    /** NFC switched off/on while the app is visible. */
    fun onAvailabilityChanged(availability: NfcAvailability): List<NfcReaderCommand> {
        return if (availability is NfcAvailability.Available) {
            if (enabled || owners.isEmpty()) {
                emptyList()
            } else {
                enabled = true
                listOf(NfcReaderCommand.EnableReaderMode)
            }
        } else {
            if (!enabled) {
                emptyList()
            } else {
                enabled = false
                listOf(NfcReaderCommand.DisableReaderMode)
            }
        }
    }

    /** Process/at test boundary: forget owners and state without emitting commands. */
    fun reset() {
        owners.clear()
        enabled = false
    }
}
