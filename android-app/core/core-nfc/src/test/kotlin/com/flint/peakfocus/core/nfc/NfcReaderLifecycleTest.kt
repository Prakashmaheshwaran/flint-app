package com.flint.peakfocus.core.nfc

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class NfcReaderLifecycleTest {

    private val available = NfcAvailability.Available
    private val disabled = NfcAvailability.Disabled
    private val unsupported = NfcAvailability.Unsupported

    @Test
    fun `resume with NFC available enables the reader once`() {
        val lifecycle = NfcReaderLifecycle()

        assertEquals(listOf(NfcReaderCommand.EnableReaderMode), lifecycle.onResume(available))
        assertTrue(lifecycle.isScanning)
    }

    @Test
    fun `a second resume without pause does not enable twice`() {
        val lifecycle = NfcReaderLifecycle()

        lifecycle.onResume(available)
        assertEquals(emptyList<NfcReaderCommand>(), lifecycle.onResume(available))
        assertTrue(lifecycle.isScanning)
    }

    @Test
    fun `pause while scanning disables the reader`() {
        val lifecycle = NfcReaderLifecycle()

        lifecycle.onResume(available)
        assertEquals(listOf(NfcReaderCommand.DisableReaderMode), lifecycle.onPause())
        assertFalse(lifecycle.isScanning)
    }

    @Test
    fun `pause while idle emits nothing`() {
        val lifecycle = NfcReaderLifecycle()

        assertEquals(emptyList<NfcReaderCommand>(), lifecycle.onPause())
        assertFalse(lifecycle.isScanning)
    }

    @Test
    fun `pause then resume re-enables exactly once`() {
        val lifecycle = NfcReaderLifecycle()

        lifecycle.onResume(available)
        lifecycle.onPause()
        assertEquals(listOf(NfcReaderCommand.EnableReaderMode), lifecycle.onResume(available))
        assertTrue(lifecycle.isScanning)
    }

    @Test
    fun `resume never enables when NFC is switched off`() {
        val lifecycle = NfcReaderLifecycle()

        assertEquals(emptyList<NfcReaderCommand>(), lifecycle.onResume(disabled))
        assertFalse(lifecycle.isScanning)
    }

    @Test
    fun `resume never enables when there is no NFC hardware`() {
        val lifecycle = NfcReaderLifecycle()

        assertEquals(emptyList<NfcReaderCommand>(), lifecycle.onResume(unsupported))
        assertFalse(lifecycle.isScanning)
    }

    @Test
    fun `switching NFC off mid-scan disables the reader`() {
        val lifecycle = NfcReaderLifecycle()

        lifecycle.onResume(available)
        assertEquals(listOf(NfcReaderCommand.DisableReaderMode), lifecycle.onAvailabilityChanged(disabled))
        assertFalse(lifecycle.isScanning)
    }

    @Test
    fun `switching NFC back on while visible re-enables the reader`() {
        val lifecycle = NfcReaderLifecycle()

        lifecycle.onResume(disabled)
        assertEquals(listOf(NfcReaderCommand.EnableReaderMode), lifecycle.onAvailabilityChanged(available))
        assertTrue(lifecycle.isScanning)
    }

    @Test
    fun `availability change that keeps NFC available does not enable twice`() {
        val lifecycle = NfcReaderLifecycle()

        lifecycle.onResume(available)
        assertEquals(emptyList<NfcReaderCommand>(), lifecycle.onAvailabilityChanged(available))
    }

    @Test
    fun `tag callbacks are accepted only while scanning`() {
        val lifecycle = NfcReaderLifecycle()

        assertFalse("idle must ignore a stray callback", lifecycle.onTagReceived())

        lifecycle.onResume(available)
        assertTrue(lifecycle.onTagReceived())

        lifecycle.onPause()
        assertFalse("a late callback after pause must be ignored", lifecycle.onTagReceived())
    }

    // ---- S1.1: repeated events, disposal and flapping availability ----

    @Test
    fun `repeated resume events enable only once`() {
        val lifecycle = NfcReaderLifecycle()

        assertEquals(listOf(NfcReaderCommand.EnableReaderMode), lifecycle.onResume(available))
        assertEquals(emptyList<NfcReaderCommand>(), lifecycle.onResume(available))
        assertEquals(emptyList<NfcReaderCommand>(), lifecycle.onResume(available))
        assertTrue(lifecycle.isScanning)
    }

    @Test
    fun `repeated pause events disable only once`() {
        val lifecycle = NfcReaderLifecycle()

        lifecycle.onResume(available)
        assertEquals(listOf(NfcReaderCommand.DisableReaderMode), lifecycle.onPause())
        assertEquals(emptyList<NfcReaderCommand>(), lifecycle.onPause())
        assertEquals(emptyList<NfcReaderCommand>(), lifecycle.onPause())
        assertFalse(lifecycle.isScanning)
    }

    @Test
    fun `disposal after pause issues no further disable`() {
        // ON_PAUSE then ON_DESTROY then composition dispose can all fire for one exit.
        val lifecycle = NfcReaderLifecycle()

        lifecycle.onResume(available)
        assertEquals(listOf(NfcReaderCommand.DisableReaderMode), lifecycle.onPause())
        assertEquals(emptyList<NfcReaderCommand>(), lifecycle.onPause())   // ON_DESTROY
        assertEquals(emptyList<NfcReaderCommand>(), lifecycle.onPause())   // dispose
    }

    @Test
    fun `disposal without a pause still disables exactly once`() {
        val lifecycle = NfcReaderLifecycle()

        lifecycle.onResume(available)
        assertEquals(listOf(NfcReaderCommand.DisableReaderMode), lifecycle.onPause())
        assertFalse(lifecycle.isScanning)
    }

    @Test
    fun `switching NFC off then on while visible disables then re-enables`() {
        val lifecycle = NfcReaderLifecycle()

        lifecycle.onResume(available)
        assertEquals(listOf(NfcReaderCommand.DisableReaderMode), lifecycle.onAvailabilityChanged(disabled))
        assertEquals(listOf(NfcReaderCommand.EnableReaderMode), lifecycle.onAvailabilityChanged(available))
        assertTrue(lifecycle.isScanning)
    }

    @Test
    fun `repeated NFC-off notifications issue no extra commands`() {
        val lifecycle = NfcReaderLifecycle()

        lifecycle.onResume(available)
        assertEquals(listOf(NfcReaderCommand.DisableReaderMode), lifecycle.onAvailabilityChanged(disabled))
        assertEquals(emptyList<NfcReaderCommand>(), lifecycle.onAvailabilityChanged(disabled))
        assertEquals(emptyList<NfcReaderCommand>(), lifecycle.onAvailabilityChanged(unsupported))
    }

    @Test
    fun `late callback after an NFC-off transition is ignored`() {
        val lifecycle = NfcReaderLifecycle()

        lifecycle.onResume(available)
        lifecycle.onAvailabilityChanged(disabled)
        assertFalse(lifecycle.onTagReceived())
    }
}
