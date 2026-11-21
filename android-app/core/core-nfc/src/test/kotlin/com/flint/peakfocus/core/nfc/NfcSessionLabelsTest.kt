package com.flint.peakfocus.core.nfc

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

/** D-07 dual naming: alias primary, current group name secondary, safe degradation. */
class NfcSessionLabelsTest {

    private val groups = mapOf("g1" to "Sleep Routine", "g2" to "Work Mode")

    private fun lookup(id: String): String? = groups[id]

    @Test
    fun `alias is primary and group name is secondary`() {
        val labels = NfcSessionDisplay.labels("Bedtime", "g1", ::lookup)
        assertEquals("Bedtime", labels.primary)
        assertEquals("Sleep Routine", labels.secondary)
        assertEquals("App group: Sleep Routine", labels.secondaryText)
    }

    @Test
    fun `a renamed group shows its current name`() {
        val renamed = mapOf("g1" to "Night Routine")
        val labels = NfcSessionDisplay.labels("Bedtime", "g1") { renamed[it] }
        assertEquals("Bedtime", labels.primary)
        assertEquals("App group: Night Routine", labels.secondaryText)
    }

    @Test
    fun `reassignment to another group shows the new group`() {
        val labels = NfcSessionDisplay.labels("Bedtime", "g2", ::lookup)
        assertEquals("Bedtime", labels.primary)
        assertEquals("App group: Work Mode", labels.secondaryText)
    }

    @Test
    fun `a deleted group degrades to alias only`() {
        val labels = NfcSessionDisplay.labels("Bedtime", "gone", ::lookup)
        assertEquals("Bedtime", labels.primary)
        assertNull(labels.secondary)
        assertNull(labels.secondaryText)
    }

    @Test
    fun `missing context degrades to alias only`() {
        val labels = NfcSessionDisplay.labels("Bedtime", null, ::lookup)
        assertEquals("Bedtime", labels.primary)
        assertNull(labels.secondaryText)
    }

    @Test
    fun `a blank group name degrades to alias only`() {
        val labels = NfcSessionDisplay.labels("Bedtime", "blank") { "  " }
        assertEquals("Bedtime", labels.primary)
        assertNull(labels.secondaryText)
    }

    @Test
    fun `non-NFC sessions keep their single name`() {
        // Non-NFC starts have no side-table entry, so the presentation is unchanged.
        val labels = NfcSessionDisplay.labels("Focus timer", null) { error("must not be consulted") }
        assertEquals("Focus timer", labels.primary)
        assertNull(labels.secondary)
    }

    @Test
    fun `an empty alias falls back to the existing default name`() {
        assertEquals("Focus", NfcSessionDisplay.labels("", "g1", ::lookup).primary)
    }
}
