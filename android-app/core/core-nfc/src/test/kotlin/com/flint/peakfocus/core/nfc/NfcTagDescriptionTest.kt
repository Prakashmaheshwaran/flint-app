package com.flint.peakfocus.core.nfc

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Test
import java.io.IOException

class NfcTagDescriptionTest {

    private fun unhex(s: String): ByteArray =
        ByteArray(s.length / 2) { i -> s.substring(i * 2, i * 2 + 2).toInt(16).toByte() }

    private val tokenA = unhex("000102030405060708090a0b0c0d0e0f")
    private val validPayload = checkNotNull(NfcPayload.encode(tokenA))

    private fun ourRecord(payload: ByteArray?) =
        NfcTagDescription.RawRecord(NfcPayload.MIME_TYPE, payload)

    @Test
    fun `a well formed Flint record is recognised`() {
        assertEquals(
            NfcTagDescription.RECOGNISED,
            NfcTagDescription.describe { listOf(ourRecord(validPayload)) },
        )
    }

    @Test
    fun `an IOException while reading is reported as unreadable and never as recognised`() {
        val text = NfcTagDescription.describe { throw IOException("tag lost") }
        assertEquals(NfcTagDescription.UNREADABLE, text)
        assertFalse("unreadable must not claim recognition", text == NfcTagDescription.RECOGNISED)
    }

    @Test
    fun `a runtime exception while reading is reported as unreadable`() {
        val text = NfcTagDescription.describe { throw IllegalStateException("transceive failed") }
        assertEquals(NfcTagDescription.UNREADABLE, text)
        assertFalse(text == NfcTagDescription.RECOGNISED)
    }

    @Test
    fun `no NDEF technology is reported distinctly from unreadable`() {
        assertEquals(NfcTagDescription.NO_NDEF, NfcTagDescription.describe { null })
    }

    @Test
    fun `an empty record list is reported as no readable message`() {
        assertEquals(NfcTagDescription.NO_MESSAGE, NfcTagDescription.describe { emptyList() })
    }

    @Test
    fun `a foreign record type is never treated as a Flint tag`() {
        val text = NfcTagDescription.describe {
            listOf(NfcTagDescription.RawRecord("text/plain", "hello".toByteArray()))
        }
        assertEquals(NfcTagDescription.FOREIGN, text)
    }

    @Test
    fun `our MIME type with a malformed payload is not recognised`() {
        val text = NfcTagDescription.describe { listOf(ourRecord(ByteArray(4))) }
        assertFalse("malformed payload must not be recognised", text == NfcTagDescription.RECOGNISED)
        assertEquals("Not a Flint tag: wrong length.", text)
    }

    @Test
    fun `our MIME type with a corrupted payload is not recognised`() {
        val corrupted = validPayload.copyOf().also { it[5] = (it[5].toInt() xor 0x01).toByte() }
        val text = NfcTagDescription.describe { listOf(ourRecord(corrupted)) }
        assertFalse(text == NfcTagDescription.RECOGNISED)
        assertEquals("Not a Flint tag: bad crc.", text)
    }

    @Test
    fun `a null payload is not recognised`() {
        assertEquals(NfcTagDescription.NO_MESSAGE, NfcTagDescription.describe { listOf(ourRecord(null)) })
    }

    @Test
    fun `our record is found even when it is not the first record`() {
        val text = NfcTagDescription.describe {
            listOf(
                NfcTagDescription.RawRecord("text/plain", "first".toByteArray()),
                ourRecord(validPayload),
            )
        }
        assertEquals(NfcTagDescription.RECOGNISED, text)
    }

    @Test
    fun `unreadable, no-ndef, no-message and foreign are all distinct from recognised`() {
        val outcomes = setOf(
            NfcTagDescription.UNREADABLE,
            NfcTagDescription.NO_NDEF,
            NfcTagDescription.NO_MESSAGE,
            NfcTagDescription.FOREIGN,
            NfcTagDescription.RECOGNISED,
        )
        assertEquals("each outcome needs distinct copy", 5, outcomes.size)
    }
}
