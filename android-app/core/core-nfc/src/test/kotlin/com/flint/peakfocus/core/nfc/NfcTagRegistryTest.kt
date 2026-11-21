package com.flint.peakfocus.core.nfc

import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class NfcTagRegistryTest {

    private val tokenHex = "000102030405060708090a0b0c0d0e0f"

    private fun registration(targetId: String = "group-1", enabled: Boolean = true) = NfcTagRegistration(
        tokenHex = tokenHex,
        alias = "Bedroom Sleep",
        targetKind = NfcTargetKind.APP_GROUP,
        targetId = targetId,
        durationMinutes = 30,
        breakLevel = NfcBreakLevel.HARDER,
        enabled = enabled,
        createdAtMs = 1_700_000_000_000L,
    )

    @Test
    fun `add then get returns the record`() = runBlocking {
        val registry = InMemoryNfcTagRegistry()
        assertNull(registry.add(registration()))
        assertEquals("Bedroom Sleep", registry.get(tokenHex)?.alias)
        assertEquals(NfcBreakLevel.HARDER, registry.get(tokenHex)?.breakLevel)
    }

    @Test
    fun `a duplicate token is refused and the original is preserved`() = runBlocking {
        val registry = InMemoryNfcTagRegistry()
        registry.add(registration(targetId = "group-1"))

        assertEquals(NfcRegistryError.DUPLICATE_TOKEN, registry.add(registration(targetId = "group-2")))
        assertEquals("group-1", registry.get(tokenHex)?.targetId)
        assertEquals(1, registry.all().size)
    }

    @Test
    fun `reassign replaces the mapping for the same token`() = runBlocking {
        val registry = InMemoryNfcTagRegistry(listOf(registration(targetId = "group-1")))

        assertNull(registry.reassign(tokenHex, registration(targetId = "group-2")))
        assertEquals("group-2", registry.get(tokenHex)?.targetId)
        assertEquals(1, registry.all().size)
    }

    @Test
    fun `reassigning an unknown token is refused`() = runBlocking {
        val registry = InMemoryNfcTagRegistry()
        assertEquals(NfcRegistryError.NOT_FOUND, registry.reassign(tokenHex, registration()))
    }

    @Test
    fun `disable and remove behave distinctly`() = runBlocking {
        val registry = InMemoryNfcTagRegistry(listOf(registration()))

        assertNull(registry.setEnabled(tokenHex, false))
        assertFalse(registry.get(tokenHex)!!.enabled)
        assertTrue(registry.remove(tokenHex))
        assertNull(registry.get(tokenHex))
    }

    @Test
    fun `codec round trips every field`() = runBlocking {
        val source = listOf(
            registration(targetId = "group-1"),
            registration(targetId = "group-2").copy(
                tokenHex = "101112131415161718191a1b1c1d1e1f",
                alias = "Desk | Study",
                durationMinutes = 1,
                enabled = false,
                uidHintHex = "04a1b2c3d4e5f6",
            ),
        )

        val decoded = NfcRegistrationCodec.decode(NfcRegistrationCodec.encode(source))

        assertEquals(2, decoded.size)
        val first = decoded.first { it.tokenHex == tokenHex }
        assertEquals("group-1", first.targetId)
        assertEquals(30, first.durationMinutes)
        val second = decoded.first { it.tokenHex == "101112131415161718191a1b1c1d1e1f" }
        assertEquals("Desk | Study", second.alias)
        assertEquals(1, second.durationMinutes)
        assertFalse(second.enabled)
        assertEquals("04a1b2c3d4e5f6", second.uidHintHex)
    }

    @Test
    fun `a bad header rejects the whole document`() = runBlocking {
        assertThrowsCorrupt("GARBAGE\n")
    }

    @Test
    fun `an unsupported format version rejects the whole document`() = runBlocking {
        assertThrowsCorrupt("FLINT-NFC-REGISTRY\t3\n")
    }

    @Test
    fun `a bad record shape rejects the whole document`() = runBlocking {
        assertThrowsCorrupt("FLINT-NFC-REGISTRY\t2\n$tokenHex\tonly-three\tfields\n")
    }

    @Test
    fun `an unsupported record schema rejects the whole document`() = runBlocking {
        val encoded = NfcRegistrationCodec.encode(listOf(registration()))
        assertThrowsCorrupt(encoded.replace("\t2\n", "\t3\n").replace("\t2\n", "\t2\n").let {
            // Tamper the record's schemaVersion (last field) rather than the header.
            val lines = it.trimEnd('\n').split('\n').toMutableList()
            lines[1] = lines[1].dropLast(1) + "3"
            lines.joinToString("\n") + "\n"
        })
    }

    @Test
    fun `a duplicate token inside the document rejects the whole load`() = runBlocking {
        val one = NfcRegistrationCodec.encode(listOf(registration())).trimEnd('\n').split('\n')
        val duplicated = (listOf(one[0]) + one.drop(1) + one.drop(1)).joinToString("\n") + "\n"
        assertThrowsCorrupt(duplicated)
    }

    @Test
    fun `an invalid record rejects the whole load`() = runBlocking {
        val encoded = NfcRegistrationCodec.encode(listOf(registration()))
        // Corrupt the target kind to something unknown.
        assertThrowsCorrupt(encoded.replace("APP_GROUP", "NOT_A_KIND"))
    }

    @Test
    fun `validation rejects out-of-contract fields`() = runBlocking {
        assertEquals(NfcRegistrationError.TOKEN_INVALID, validateRegistration(registration().copy(tokenHex = "abc")))
        assertEquals(NfcRegistrationError.ALIAS_EMPTY, validateRegistration(registration().copy(alias = "  ")))
        assertEquals(
            NfcRegistrationError.ALIAS_TOO_LONG,
            validateRegistration(registration().copy(alias = "a".repeat(65))),
        )
        assertEquals(
            NfcRegistrationError.ALIAS_CONTROL_CHARS,
            validateRegistration(registration().copy(alias = "bed\nroom")),
        )
        assertEquals(
            NfcRegistrationError.DURATION_RANGE,
            validateRegistration(registration().copy(durationMinutes = 0)),
        )
        assertEquals(
            NfcRegistrationError.DURATION_RANGE,
            validateRegistration(registration().copy(durationMinutes = 1441)),
        )
        assertEquals(
            NfcRegistrationError.SCHEMA_UNSUPPORTED,
            validateRegistration(registration().copy(schemaVersion = 3)),
        )
        assertNull(validateRegistration(registration().copy(alias = "a".repeat(64))))
    }

    @Test
    fun `only EASY and HARDER break levels exist, so HARDCORE cannot be registered`() = runBlocking {
        assertEquals(setOf(NfcBreakLevel.EASY, NfcBreakLevel.HARDER), NfcBreakLevel.entries.toSet())
        assertNotEquals(3, NfcBreakLevel.entries.size)
    }

    @Test
    fun `clear removes every registration`() = runBlocking {
        val registry = InMemoryNfcTagRegistry(listOf(registration()))
        registry.clear()
        assertEquals(0, registry.all().size)
        assertNull(registry.get(tokenHex))
    }

    private fun assertThrowsCorrupt(text: String) {
        try {
            NfcRegistrationCodec.decode(text)
            throw AssertionError("expected NfcStoredRegistryCorrupt")
        } catch (expected: NfcStoredRegistryCorrupt) {
            // whole document rejected, nothing partially imported
        }
    }

    @Test
    fun `base64url encode decode round-trips representative byte lengths`() {
        val cases = listOf(
            ByteArray(0),
            byteArrayOf(0x00),
            byteArrayOf(0x7F, 0x80.toByte()),
            byteArrayOf(1, 2, 3),
            ByteArray(16) { it.toByte() },
            ByteArray(32) { (it * 7).toByte() },
        )
        for (bytes in cases) {
            val encoded = NfcBase64Url.encode(bytes)
            assertTrue("padding emitted for ${bytes.size} bytes: $encoded", !encoded.contains('='))
            assertTrue(bytes.contentEquals(NfcBase64Url.decode(encoded)))
        }
    }

    @Test
    fun `base64url known-answer vectors match url-safe alphabet`() {
        assertEquals("Zm9vYmFy", NfcBase64Url.encode("foobar".toByteArray()))
        assertEquals("foobar", String(NfcBase64Url.decode("Zm9vYmFy")))

        val urlBytes = byteArrayOf(0xFB.toByte(), 0xFF.toByte())
        assertEquals("-_8", NfcBase64Url.encode(urlBytes))
        assertTrue(urlBytes.contentEquals(NfcBase64Url.decode("-_8")))
    }

    @Test
    fun `base64url decode accepts padded and unpadded while encode never pads`() {
        assertEquals("foob", String(NfcBase64Url.decode("Zm9vYg")))
        assertEquals("foob", String(NfcBase64Url.decode("Zm9vYg==")))
        assertEquals("fo", String(NfcBase64Url.decode("Zm8")))
        assertEquals("fo", String(NfcBase64Url.decode("Zm8=")))

        for (sample in listOf("", "f", "fo", "foo", "foob", "fooba", "foobar")) {
            val encoded = NfcBase64Url.encode(sample.toByteArray())
            assertTrue("padding emitted for '$sample': $encoded", !encoded.contains('='))
            assertEquals(sample, String(NfcBase64Url.decode(encoded)))
        }
    }

    @Test
    fun `base64url decode rejects malformed inputs`() {
        assertMalformedBase64Url("a")      // impossible length (len % 4 == 1)
        assertMalformedBase64Url("ab*c")   // illegal character
        assertMalformedBase64Url("a=")     // stray padding
    }

    @Test
    fun `codec round-trips a non-ascii alias and remains valid`() {
        val nonAscii = registration().copy(alias = "Bédtime · 読書")
        assertNull(validateRegistration(nonAscii))

        val encoded = NfcRegistrationCodec.encode(listOf(nonAscii))
        val decoded = NfcRegistrationCodec.decode(encoded)

        assertEquals(1, decoded.size)
        assertEquals("Bédtime · 読書", decoded[0].alias)
        assertEquals(nonAscii, decoded[0])
        assertNull(validateRegistration(decoded[0]))
    }

    @Test
    fun `codec encoded form remains compatible with previous Base64url algorithm`() {
        // Matches java.util.Base64.getUrlEncoder().withoutPadding() for the same record fields.
        val expected = "FLINT-NFC-REGISTRY\t2\n" +
            "000102030405060708090a0b0c0d0e0f\tQmVkcm9vbSBTbGVlcA\tAPP_GROUP\tZ3JvdXAtMQ\t30\tHARDER\t1\t1700000000000\t\t2\n"
        assertEquals(expected, NfcRegistrationCodec.encode(listOf(registration())))
        assertEquals(listOf(registration()), NfcRegistrationCodec.decode(expected))
    }

    private fun assertMalformedBase64Url(text: String) {
        try {
            NfcBase64Url.decode(text)
            throw AssertionError("expected IllegalArgumentException for $text")
        } catch (expected: IllegalArgumentException) {
            // malformed input rejected
        }
    }
}
