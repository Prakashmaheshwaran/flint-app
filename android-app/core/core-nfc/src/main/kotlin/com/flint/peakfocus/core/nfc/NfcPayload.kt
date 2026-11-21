package com.flint.peakfocus.core.nfc

/** Outcome of interpreting an NDEF record payload from a tag. */
sealed interface NfcPayloadResult {

    /**
     * A well-formed v1 Flint tag. [token] is an opaque identifier — it is **not** authentication
     * and carries no authority by itself. S1 does not resolve it to anything.
     */
    data class FlintTag(val token: ByteArray) : NfcPayloadResult

    /** Anything else: foreign tag, malformed record, unsupported version, corruption. */
    data class NotFlint(val reason: Reason) : NfcPayloadResult

    enum class Reason { WRONG_LENGTH, UNSUPPORTED_VERSION, BAD_TOKEN, BAD_CRC }
}

/**
 * The approved 19-byte NFC payload (see docs/research/nfc-automation/phase-1/s2/payload-specification.md).
 *
 *   0        version = 0x01
 *   1..16    token   (16 bytes, opaque, not authentication)
 *   17       flags   (v1 readers ignore it; writers write 0)
 *   18       CRC-8/ATM over bytes 0..17
 *
 * Record type is the MIME type [MIME_TYPE]. Never a URL: a URI record would let the OS hand the
 * tag to another app.
 *
 * The CRC detects accidental corruption only. It provides no authentication and no anti-cloning
 * protection — anyone can recompute it.
 */
object NfcPayload {

    const val MIME_TYPE = "application/x-flint-nfc"
    const val VERSION: Int = 0x01
    const val LENGTH: Int = 19
    const val TOKEN_BYTES: Int = 16

    private const val OFFSET_TOKEN = 1
    private const val OFFSET_FLAGS = 17
    private const val OFFSET_CRC = 18

    /** CRC-8/ATM: poly 0x07, init 0x00, RefIn/RefOut false, XorOut 0x00 (check: "123456789" -> 0xF4). */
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

    /** Writers must pass flags = 0. Returns null on developer error; never throws on tag input. */
    fun encode(token: ByteArray, flags: Int = 0): ByteArray? {
        if (token.size != TOKEN_BYTES) return null
        if (token.all { it == 0.toByte() }) return null
        if (flags != 0) return null
        val out = ByteArray(LENGTH)
        out[0] = VERSION.toByte()
        token.copyInto(out, OFFSET_TOKEN)
        out[OFFSET_FLAGS] = flags.toByte()
        out[OFFSET_CRC] = crc8(out, 0, OFFSET_CRC).toByte()
        return out
    }

    /** Fail closed: every rejection is a value, never an exception. */
    fun decode(raw: ByteArray?): NfcPayloadResult {
        if (raw == null || raw.size != LENGTH) {
            return NfcPayloadResult.NotFlint(NfcPayloadResult.Reason.WRONG_LENGTH)
        }
        if ((raw[0].toInt() and 0xFF) != VERSION) {
            return NfcPayloadResult.NotFlint(NfcPayloadResult.Reason.UNSUPPORTED_VERSION)
        }
        val token = raw.copyOfRange(OFFSET_TOKEN, OFFSET_TOKEN + TOKEN_BYTES)
        if (token.all { it == 0.toByte() }) {
            return NfcPayloadResult.NotFlint(NfcPayloadResult.Reason.BAD_TOKEN)
        }
        if (crc8(raw, 0, OFFSET_CRC) != (raw[OFFSET_CRC].toInt() and 0xFF)) {
            return NfcPayloadResult.NotFlint(NfcPayloadResult.Reason.BAD_CRC)
        }
        return NfcPayloadResult.FlintTag(token)
    }

    /** Test/diagnostic helper. UI must not display a full token. */
    fun hex(bytes: ByteArray): String = bytes.joinToString("") { "%02x".format(it) }
}
