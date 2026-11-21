package com.flint.peakfocus.core.nfc

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class NfcCapabilityTest {

    @Test
    fun `no NFC feature is Unsupported even if an adapter is reported`() {
        assertEquals(
            NfcAvailability.Unsupported,
            NfcCapability.classify(hasNfcFeature = false, adapterPresent = true, adapterEnabled = true),
        )
    }

    @Test
    fun `feature present but no adapter is Unsupported`() {
        assertEquals(
            NfcAvailability.Unsupported,
            NfcCapability.classify(hasNfcFeature = true, adapterPresent = false, adapterEnabled = false),
        )
    }

    @Test
    fun `adapter present but switched off is Disabled`() {
        assertEquals(
            NfcAvailability.Disabled,
            NfcCapability.classify(hasNfcFeature = true, adapterPresent = true, adapterEnabled = false),
        )
    }

    @Test
    fun `adapter present and enabled is Available`() {
        assertEquals(
            NfcAvailability.Available,
            NfcCapability.classify(hasNfcFeature = true, adapterPresent = true, adapterEnabled = true),
        )
    }

    @Test
    fun `Disable and Unsupported are never conflated`() {
        // The two states need different copy: one is fixable in settings, the other is permanent.
        val disabled = NfcCapability.classify(true, true, false)
        val unsupported = NfcCapability.classify(false, false, false)
        assertTrue("Disabled and Unsupported must stay distinct", disabled != unsupported)
    }
}
