package com.flint.peakfocus.core.nfc

/**
 * Pure classification of NFC availability from the three facts the platform can give us.
 *
 * Keeping this out of the Android layer is what makes the no-NFC branch testable without a
 * device: the adapter binding supplies the facts, this decides the state.
 */
object NfcCapability {

    /**
     * @param hasNfcFeature  `PackageManager.hasSystemFeature(FEATURE_NFC)`
     * @param adapterPresent `NfcAdapter.getDefaultAdapter(context) != null`
     * @param adapterEnabled `NfcAdapter.isEnabled()`
     *
     * Both signals are required for availability. They normally agree; some OEM builds and
     * unusual configurations can disagree, and the safe reading is "cannot use NFC".
     */
    fun classify(
        hasNfcFeature: Boolean,
        adapterPresent: Boolean,
        adapterEnabled: Boolean,
    ): NfcAvailability = when {
        !hasNfcFeature || !adapterPresent -> NfcAvailability.Unsupported
        !adapterEnabled -> NfcAvailability.Disabled
        else -> NfcAvailability.Available
    }
}
