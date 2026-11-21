package com.flint.peakfocus.core.nfc

/**
 * Whether NFC can be used at all on this device.
 *
 * Three states, deliberately distinct because they need different user copy:
 *  - [Available]   hardware present and the radio is on
 *  - [Disabled]    hardware present, but the user switched NFC off — fixable in settings
 *  - [Unsupported] no NFC hardware — not fixable, the entry point should be hidden
 *
 * S1 never promises more than this: a foreground reader session is only ever attempted in
 * [Available].
 */
sealed interface NfcAvailability {
    data object Available : NfcAvailability
    data object Disabled : NfcAvailability
    data object Unsupported : NfcAvailability
}
