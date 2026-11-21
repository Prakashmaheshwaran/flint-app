package com.flint.peakfocus.core.nfc

import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class NfcPayloadTest {

    private fun unhex(s: String): ByteArray =
        ByteArray(s.length / 2) { i -> s.substring(i * 2, i * 2 + 2).toInt(16).toByte() }

    private val tokenA = unhex("000102030405060708090a0b0c0d0e0f")

    @Test
    fun `CRC-8 ATM known answer for 123456789 is 0xF4`() {
        val check = "123456789".toByteArray(Charsets.US_ASCII)
        assertEquals(0xF4, NfcPayload.crc8(check, 0, check.size))
    }

    @Test
    fun `encoding produces the approved 19 byte layout`() {
        val encoded = NfcPayload.encode(tokenA)
        assertNotNull(encoded)
        checkNotNull(encoded)

        assertEquals(19, encoded.size)
        assertEquals(0x01, encoded[0].toInt() and 0xFF)
        assertArrayEquals(tokenA, encoded.copyOfRange(1, 17))
        assertEquals(0x00, encoded[17].toInt() and 0xFF)
        assertEquals(NfcPayload.crc8(encoded, 0, 18), encoded[18].toInt() and 0xFF)
    }

    @Test
    fun `shared fixture vector matches the cross-platform reference`() {
        val encoded = NfcPayload.encode(tokenA)
        assertEquals("01000102030405060708090a0b0c0d0e0f00ea", NfcPayload.hex(checkNotNull(encoded)))
    }

    @Test
    fun `decode round trips a well formed payload`() {
        val encoded = checkNotNull(NfcPayload.encode(tokenA))
        val result = NfcPayload.decode(encoded)

        assertTrue(result is NfcPayloadResult.FlintTag)
        assertArrayEquals(tokenA, (result as NfcPayloadResult.FlintTag).token)
    }

    @Test
    fun `wrong length is rejected`() {
        assertEquals(
            NfcPayloadResult.NotFlint(NfcPayloadResult.Reason.WRONG_LENGTH),
            NfcPayload.decode(ByteArray(18)),
        )
        assertEquals(
            NfcPayloadResult.NotFlint(NfcPayloadResult.Reason.WRONG_LENGTH),
            NfcPayload.decode(null),
        )
    }

    @Test
    fun `unsupported version is rejected rather than reinterpreted`() {
        val encoded = checkNotNull(NfcPayload.encode(tokenA)).copyOf()
        encoded[0] = 0x02
        encoded[18] = NfcPayload.crc8(encoded, 0, 18).toByte()

        assertEquals(
            NfcPayloadResult.NotFlint(NfcPayloadResult.Reason.UNSUPPORTED_VERSION),
            NfcPayload.decode(encoded),
        )
    }

    @Test
    fun `single bit corruption is caught by the CRC`() {
        val good = checkNotNull(NfcPayload.encode(tokenA))
        for (bit in 0 until 19 * 8) {
            val bad = good.copyOf()
            bad[bit / 8] = (bad[bit / 8].toInt() xor (1 shl (bit % 8))).toByte()
            assertTrue("bit $bit was accepted", NfcPayload.decode(bad) !is NfcPayloadResult.FlintTag)
        }
    }

    @Test
    fun `all zero token is rejected`() {
        val raw = ByteArray(19)
        raw[0] = 0x01
        raw[18] = NfcPayload.crc8(raw, 0, 18).toByte()

        assertEquals(
            NfcPayloadResult.NotFlint(NfcPayloadResult.Reason.BAD_TOKEN),
            NfcPayload.decode(raw),
        )
    }

    @Test
    fun `v1 readers ignore the flags byte`() {
        val encoded = checkNotNull(NfcPayload.encode(tokenA)).copyOf()
        encoded[17] = 0x01
        encoded[18] = NfcPayload.crc8(encoded, 0, 18).toByte()

        assertTrue(NfcPayload.decode(encoded) is NfcPayloadResult.FlintTag)
    }

    @Test
    fun `encode refuses developer errors instead of throwing`() {
        assertNull("short token", NfcPayload.encode(ByteArray(4)))
        assertNull("all-zero token", NfcPayload.encode(ByteArray(16)))
        assertNull("non-zero flags", NfcPayload.encode(tokenA, flags = 1))
    }
}
