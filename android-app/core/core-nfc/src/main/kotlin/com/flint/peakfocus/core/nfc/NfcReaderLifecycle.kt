package com.flint.peakfocus.core.nfc

/** What the platform binding should do in response to a lifecycle event. */
sealed interface NfcReaderCommand {
    data object EnableReaderMode : NfcReaderCommand
    data object DisableReaderMode : NfcReaderCommand
}

/**
 * Foreground-only reader lifecycle, as a pure state machine.
 *
 * The binding calls [onResume] from `Activity.onResume`, [onPause] from `Activity.onPause`, and
 * [onAvailabilityChanged] when the adapter state or feature set changes. It then applies the
 * returned commands to `NfcAdapter.enableReaderMode` / `disableReaderMode`.
 *
 * Guarantees (each covered by a unit test):
 *  - never enables twice without an intervening pause;
 *  - never leaves the reader enabled after a pause;
 *  - never enables when NFC is off or absent;
 *  - a tag callback that arrives while not scanning is ignored;
 *  - NFC being switched off mid-scan disables the reader.
 *
 * Deliberately absent: any notion of a registered tag, a target app group, or session execution.
 * S1 stops at "a well-formed Flint payload was observed".
 */
class NfcReaderLifecycle {

    enum class State { IDLE, SCANNING }

    var state: State = State.IDLE
        private set

    val isScanning: Boolean get() = state == State.SCANNING

    /**
     * Called when the screen resumes. Enables the reader exactly when NFC is usable and it is not
     * already running.
     */
    fun onResume(availability: NfcAvailability): List<NfcReaderCommand> {
        if (availability !is NfcAvailability.Available) {
            return if (state == State.SCANNING) {
                state = State.IDLE
                listOf(NfcReaderCommand.DisableReaderMode)
            } else {
                emptyList()
            }
        }
        if (state == State.SCANNING) return emptyList()   // no duplicate enable
        state = State.SCANNING
        return listOf(NfcReaderCommand.EnableReaderMode)
    }

    /** Called when the screen pauses: the reader must not survive into the background. */
    fun onPause(): List<NfcReaderCommand> {
        if (state == State.IDLE) return emptyList()
        state = State.IDLE
        return listOf(NfcReaderCommand.DisableReaderMode)
    }

    /** Called when the adapter is switched off/on while the screen is visible. */
    fun onAvailabilityChanged(availability: NfcAvailability): List<NfcReaderCommand> {
        if (availability is NfcAvailability.Available) {
            if (state == State.SCANNING) return emptyList()
            state = State.SCANNING
            return listOf(NfcReaderCommand.EnableReaderMode)
        }
        if (state == State.IDLE) return emptyList()
        state = State.IDLE
        return listOf(NfcReaderCommand.DisableReaderMode)
    }

    /**
     * Guard for the platform callback. A discovery that arrives while not scanning must never be
     * acted on (the reader should already be disabled, but Android can deliver a late callback).
     */
    fun onTagReceived(): Boolean = state == State.SCANNING
}
