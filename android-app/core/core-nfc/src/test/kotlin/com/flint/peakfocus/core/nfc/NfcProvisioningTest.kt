package com.flint.peakfocus.core.nfc

import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.security.SecureRandom

/**
 * The programming decision is the only thing standing between a user's sticker and a destructive
 * write, so every branch is asserted here rather than trusted to the Android layer.
 */
class NfcProvisioningTest {

    private val token = ByteArray(NfcPayload.TOKEN_BYTES) { (it + 1).toByte() }

    private fun flintRecord(payload: ByteArray) =
        NfcTagDescription.RawRecord(NfcPayload.MIME_TYPE, payload)

    private fun foreignRecord() =
        NfcTagDescription.RawRecord("text/plain", "hello".toByteArray())

    @Test
    fun `no ndef technology is refused`() {
        assertEquals(
            NfcProvisionPlan.Refuse(NfcProvisionRefusal.NOT_NDEF),
            NfcProvisioning.decide(records = null, writable = true, maxNdefBytes = 504, token = token),
        )
    }

    @Test
    fun `blank sticker is programmed with the approved payload`() {
        val plan = NfcProvisioning.decide(
            records = emptyList(),
            writable = true,
            maxNdefBytes = 504,
            token = token,
        )
        assertTrue(plan is NfcProvisionPlan.Program)
        val program = plan as NfcProvisionPlan.Program
        assertEquals(NfcPayload.LENGTH, program.payload.size)
        assertArrayEquals(token, program.token)
        val decoded = NfcPayload.decode(program.payload)
        assertTrue(decoded is NfcPayloadResult.FlintTag)
        assertArrayEquals(token, (decoded as NfcPayloadResult.FlintTag).token)
    }

    @Test
    fun `a locked sticker is refused before any write`() {
        assertEquals(
            NfcProvisionPlan.Refuse(NfcProvisionRefusal.READ_ONLY),
            NfcProvisioning.decide(records = emptyList(), writable = false, maxNdefBytes = 504, token = token),
        )
    }

    @Test
    fun `a sticker with foreign data is never overwritten`() {
        assertEquals(
            NfcProvisionPlan.Refuse(NfcProvisionRefusal.OCCUPIED),
            NfcProvisioning.decide(
                records = listOf(foreignRecord()),
                writable = true,
                maxNdefBytes = 504,
                token = token,
            ),
        )
    }

    @Test
    fun `foreign data is refused even when the sticker is also locked`() {
        // Locked-ness must not mask the reason: the user needs to know the sticker is not blank.
        assertEquals(
            NfcProvisionPlan.Refuse(NfcProvisionRefusal.OCCUPIED),
            NfcProvisioning.decide(
                records = listOf(foreignRecord()),
                writable = false,
                maxNdefBytes = 504,
                token = token,
            ),
        )
    }

    @Test
    fun `an existing valid flint tag is registered instead of rewritten`() {
        val existing = ByteArray(NfcPayload.TOKEN_BYTES) { 0x2A }
        val payload = NfcPayload.encode(existing)!!
        assertEquals(
            NfcProvisionPlan.RegisterExisting(NfcPayload.hex(existing)),
            NfcProvisioning.decide(
                records = listOf(flintRecord(payload)),
                writable = true,
                maxNdefBytes = 504,
                token = token,
            ),
        )
    }

    @Test
    fun `a damaged flint record is refused, not overwritten`() {
        val damaged = NfcPayload.encode(ByteArray(NfcPayload.TOKEN_BYTES) { 0x11 })!!.copyOf()
        damaged[damaged.lastIndex] = (damaged[damaged.lastIndex] + 1).toByte() // break the CRC
        assertEquals(
            NfcProvisionPlan.Refuse(NfcProvisionRefusal.CORRUPT_FLINT),
            NfcProvisioning.decide(
                records = listOf(flintRecord(damaged)),
                writable = true,
                maxNdefBytes = 504,
                token = token,
            ),
        )
    }

    @Test
    fun `a sticker too small for the record is refused`() {
        val required = NfcProvisioning.requiredBytes()
        assertEquals(
            NfcProvisionPlan.Refuse(NfcProvisionRefusal.TOO_SMALL),
            NfcProvisioning.decide(
                records = emptyList(),
                writable = true,
                maxNdefBytes = required - 1,
                token = token,
            ),
        )
        assertTrue(
            NfcProvisioning.decide(
                records = emptyList(),
                writable = true,
                maxNdefBytes = required,
                token = token,
            ) is NfcProvisionPlan.Program,
        )
    }

    @Test
    fun `unknown capacity defers to the write instead of guessing`() {
        // A formatable-but-unformatted tag has no readable maxSize yet.
        assertTrue(
            NfcProvisioning.decide(
                records = emptyList(),
                writable = true,
                maxNdefBytes = null,
                token = token,
            ) is NfcProvisionPlan.Program,
        )
    }

    @Test
    fun `an all-zero token is never encoded onto a sticker`() {
        assertEquals(
            NfcProvisionPlan.Refuse(NfcProvisionRefusal.TOO_SMALL),
            NfcProvisioning.decide(
                records = emptyList(),
                writable = true,
                maxNdefBytes = 504,
                token = ByteArray(NfcPayload.TOKEN_BYTES),
            ),
        )
    }

    @Test
    fun `fresh tokens are full length, non-zero and distinct`() {
        val random = SecureRandom()
        val first = NfcProvisioning.freshToken(random)
        val second = NfcProvisioning.freshToken(random)
        assertEquals(NfcPayload.TOKEN_BYTES, first.size)
        assertFalse(first.all { it == 0.toByte() })
        assertFalse(first.contentEquals(second))
        assertEquals(32, NfcPayload.hex(first).length)
    }

    @Test
    fun `generated tokens always satisfy the registration key shape`() {
        repeat(64) {
            val hex = NfcPayload.hex(NfcProvisioning.freshToken())
            assertEquals(hex, canonicalTokenHex(hex))
        }
    }

    @Test
    fun `every refusal has user-facing copy`() {
        NfcProvisionRefusal.values().forEach {
            assertTrue(NfcProvisioning.refusalText(it).isNotBlank())
        }
    }
}
