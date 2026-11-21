// Flint NFC — S2 payload codec (Android/Kotlin reference)
//
// STATUS: NOT COMPILED. No Android toolchain was authorised or available for this stage.
// This file exists so the Android implementer has the exact rules; it must be verified against
// `nfc-contract/payload-vectors.txt` and the Java conformance suite before use.
//
// DO NOT place this in android-app yet — S2 is contract-only.

package com.flint.peakfocus.core.nfc

object FlintNfcPayload {
    const val MIME_TYPE = "application/x-flint-nfc"
    const val VERSION: Byte = 0x01
    const val LENGTH = 19
    const val TOKEN_BYTES = 16
    private const val OFFSET_TOKEN = 1
    private const val OFFSET_FLAGS = 17
    private const val OFFSET_CRC = 18

    sealed interface DecodeResult {
        data class Ok(val token: ByteArray, val flags: Int) : DecodeResult
        data class Rejected(val reason: Reason) : DecodeResult
    }

    enum class Reason { WRONG_LENGTH, UNSUPPORTED_VERSION, BAD_TOKEN, BAD_CRC }

    /** CRC-8/ATM: poly 0x07, init 0x00, no reflection, no final xor. */
    fun crc8(data: ByteArray, offset: Int = 0, length: Int = data.size): Int {
        var crc = 0x00
        for (i in offset until offset + length) {
            crc = crc xor (data[i].toInt() and 0xFF)
            repeat(8) {
                crc = if ((crc and 0x80) != 0) ((crc shl 1) xor 0x07) and 0xFF else (crc shl 1) and 0xFF
            }
        }
        return crc and 0xFF
    }

    /** Writers MUST use flags = 0. Throws on developer error; never on tag input. */
    fun encode(token: ByteArray, flags: Int = 0): ByteArray {
        require(token.size == TOKEN_BYTES) { "token must be 16 bytes" }
        require(!token.all { it == 0.toByte() }) { "token must not be all zero" }
        require(flags == 0) { "v1 writers must write flags = 0" }
        val out = ByteArray(LENGTH)
        out[0] = VERSION
        token.copyInto(out, OFFSET_TOKEN)
        out[OFFSET_FLAGS] = flags.toByte()
        out[OFFSET_CRC] = crc8(out, 0, OFFSET_CRC).toByte()
        return out
    }

    /** Fail-closed decode. Flags are ignored by v1 readers. */
    fun decode(raw: ByteArray?): DecodeResult {
        if (raw == null || raw.size != LENGTH) return DecodeResult.Rejected(Reason.WRONG_LENGTH)
        if (raw[0] != VERSION) return DecodeResult.Rejected(Reason.UNSUPPORTED_VERSION)
        val token = raw.copyOfRange(OFFSET_TOKEN, OFFSET_TOKEN + TOKEN_BYTES)
        if (token.all { it == 0.toByte() }) return DecodeResult.Rejected(Reason.BAD_TOKEN)
        val expected = crc8(raw, 0, OFFSET_CRC)
        val actual = raw[OFFSET_CRC].toInt() and 0xFF
        if (expected != actual) return DecodeResult.Rejected(Reason.BAD_CRC)
        return DecodeResult.Ok(token, raw[OFFSET_FLAGS].toInt() and 0xFF)
    }

    /** Canonical registry key: 32 lowercase hex chars, or null when the shape is invalid. */
    fun canonicalTokenHex(token: ByteArray?): String? {
        if (token == null || token.size != TOKEN_BYTES) return null
        if (token.all { it == 0.toByte() }) return null
        return token.joinToString("") { "%02x".format(it) }
    }

    fun hexToToken(hex: String?): ByteArray? {
        val s = hex?.trim()?.lowercase() ?: return null
        if (s.length != 32 || !s.all { it in "0123456789abcdef" }) return null
        if (s.all { it == '0' }) return null
        return ByteArray(16) { s.substring(it * 2, it * 2 + 2).toInt(16).toByte() }
    }
}
