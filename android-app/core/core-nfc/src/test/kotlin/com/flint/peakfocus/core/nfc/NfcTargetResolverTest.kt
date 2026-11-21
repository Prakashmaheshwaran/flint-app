package com.flint.peakfocus.core.nfc

import com.flint.peakfocus.core.model.AppGroup
import com.flint.peakfocus.core.model.AppRef
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class NfcTargetResolverTest {

    private fun group(id: String, name: String = id) =
        AppGroup(id = id, name = name, apps = setOf(AppRef("com.example.$id")))

    @Test
    fun `zero matches is deleted`() {
        assertEquals(NfcTargetResolution.Deleted, NfcTargetResolver.resolve(listOf(group("a")), "missing"))
    }

    @Test
    fun `one match resolves to that group`() {
        val resolution = NfcTargetResolver.resolve(listOf(group("a"), group("b")), "b")
        assertTrue(resolution is NfcTargetResolution.Single)
        assertEquals("b", (resolution as NfcTargetResolution.Single).group.id)
    }

    @Test
    fun `two matches is ambiguous, never the first one`() {
        val resolution = NfcTargetResolver.resolve(
            listOf(group("a", "First"), group("a", "Second")),
            "a",
        )
        assertEquals(NfcTargetResolution.Ambiguous, resolution)
    }

    @Test
    fun `three matches is ambiguous`() {
        assertEquals(
            NfcTargetResolution.Ambiguous,
            NfcTargetResolver.resolve(listOf(group("a"), group("a"), group("a")), "a"),
        )
    }

    @Test
    fun `matching is exact, not prefix or case folded`() {
        assertEquals(NfcTargetResolution.Deleted, NfcTargetResolver.resolve(listOf(group("ab")), "a"))
        assertEquals(NfcTargetResolution.Deleted, NfcTargetResolver.resolve(listOf(group("A")), "a"))
    }

    @Test
    fun `an empty target id is treated as deleted`() {
        assertEquals(NfcTargetResolution.Deleted, NfcTargetResolver.resolve(listOf(group("a")), "   "))
    }

    @Test
    fun `registration gate refuses missing and ambiguous targets`() {
        assertEquals(
            NfcTargetRegistrationError.TARGET_MISSING,
            NfcTargetResolver.checkRegistrationTarget(listOf(group("a")), "b"),
        )
        assertEquals(
            NfcTargetRegistrationError.TARGET_AMBIGUOUS,
            NfcTargetResolver.checkRegistrationTarget(listOf(group("a"), group("a")), "a"),
        )
        assertNull(NfcTargetResolver.checkRegistrationTarget(listOf(group("a")), "a"))
    }
}
