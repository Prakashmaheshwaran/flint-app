package com.flint.peakfocus.core.nfc

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Reader-mode ownership. The two ordering cases below are the reason this type exists: Compose can
 * dispose one owner and start another in either order during a screen transition.
 */
class NfcReaderArbiterTest {

    private val available = NfcAvailability.Available
    private val disabled = NfcAvailability.Disabled

    @Test
    fun `first owner enables once`() {
        val arbiter = NfcReaderArbiter()
        assertEquals(listOf(NfcReaderCommand.EnableReaderMode), arbiter.enable("app", available))
        assertTrue(arbiter.isActive)
    }

    @Test
    fun `a second owner does not enable twice`() {
        val arbiter = NfcReaderArbiter()
        arbiter.enable("app", available)
        assertEquals(emptyList<NfcReaderCommand>(), arbiter.enable("screen", available))
    }

    @Test
    fun `non-owner disable cannot turn off another owner`() {
        val arbiter = NfcReaderArbiter()
        arbiter.enable("app", available)
        assertEquals(emptyList<NfcReaderCommand>(), arbiter.disable("screen"))
        assertTrue(arbiter.isActive)
    }

    @Test
    fun `last owner leaving disables`() {
        val arbiter = NfcReaderArbiter()
        arbiter.enable("app", available)
        assertEquals(listOf(NfcReaderCommand.DisableReaderMode), arbiter.disable("app"))
        assertFalse(arbiter.isActive)
    }

    @Test
    fun `stale disable arriving after a new owner enabled is ignored`() {
        // Screen transition: the app owner is disposed while the screen owner is already enabling.
        val arbiter = NfcReaderArbiter()
        arbiter.enable("app", available)
        arbiter.enable("screen", available)
        assertEquals(emptyList<NfcReaderCommand>(), arbiter.disable("app"))
        assertTrue("the screen still needs the reader", arbiter.isActive)
    }

    @Test
    fun `enable then disable in the other order still converges`() {
        val arbiter = NfcReaderArbiter()
        arbiter.enable("screen", available)
        // The app owner was never registered; its disposal must not disturb the screen's reader.
        assertEquals(emptyList<NfcReaderCommand>(), arbiter.disable("app"))
        assertTrue(arbiter.isActive)
        assertEquals(listOf(NfcReaderCommand.DisableReaderMode), arbiter.disable("screen"))
        assertFalse(arbiter.isActive)
    }

    @Test
    fun `nothing enables when nfc is unavailable`() {
        val arbiter = NfcReaderArbiter()
        assertEquals(emptyList<NfcReaderCommand>(), arbiter.enable("app", disabled))
        assertFalse(arbiter.isActive)
        // Later availability change brings it up for the owner that asked.
        assertEquals(listOf(NfcReaderCommand.EnableReaderMode), arbiter.onAvailabilityChanged(available))
    }

    @Test
    fun `switching nfc off disables and switching it back on restores`() {
        val arbiter = NfcReaderArbiter()
        arbiter.enable("app", available)
        assertEquals(listOf(NfcReaderCommand.DisableReaderMode), arbiter.onAvailabilityChanged(disabled))
        assertFalse(arbiter.isActive)
        assertEquals(listOf(NfcReaderCommand.EnableReaderMode), arbiter.onAvailabilityChanged(available))
        assertTrue(arbiter.isActive)
    }

    @Test
    fun `availability change with no owners stays off`() {
        val arbiter = NfcReaderArbiter()
        assertEquals(emptyList<NfcReaderCommand>(), arbiter.onAvailabilityChanged(available))
        assertFalse(arbiter.isActive)
    }

    @Test
    fun `duplicate availability-off is idempotent`() {
        val arbiter = NfcReaderArbiter()
        arbiter.enable("app", available)
        arbiter.onAvailabilityChanged(disabled)
        assertEquals(emptyList<NfcReaderCommand>(), arbiter.onAvailabilityChanged(disabled))
    }

    @Test
    fun `reset forgets owners and state`() {
        val arbiter = NfcReaderArbiter()
        arbiter.enable("app", available)
        arbiter.reset()
        assertFalse(arbiter.isActive)
        assertTrue(arbiter.activeOwners.isEmpty())
        assertEquals(listOf(NfcReaderCommand.EnableReaderMode), arbiter.enable("screen", available))
    }
}
