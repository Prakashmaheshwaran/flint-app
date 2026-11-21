package com.flint.peakfocus.core.nfc

internal object NfcBase64Url {
    private const val ALPHABET = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_"
    private val DECODE = IntArray(128) { -1 }.apply {
        for (i in ALPHABET.indices) {
            this[ALPHABET[i].code] = i
        }
    }

    fun encode(bytes: ByteArray): String {
        if (bytes.isEmpty()) return ""
        val out = StringBuilder((bytes.size * 4 + 2) / 3)
        var i = 0
        val n = bytes.size
        while (i < n) {
            val b0 = bytes[i++].toInt() and 0xFF
            if (i == n) {
                out.append(ALPHABET[b0 shr 2])
                out.append(ALPHABET[(b0 and 0x03) shl 4])
                break
            }
            val b1 = bytes[i++].toInt() and 0xFF
            if (i == n) {
                out.append(ALPHABET[b0 shr 2])
                out.append(ALPHABET[((b0 and 0x03) shl 4) or (b1 shr 4)])
                out.append(ALPHABET[(b1 and 0x0F) shl 2])
                break
            }
            val b2 = bytes[i++].toInt() and 0xFF
            out.append(ALPHABET[b0 shr 2])
            out.append(ALPHABET[((b0 and 0x03) shl 4) or (b1 shr 4)])
            out.append(ALPHABET[((b1 and 0x0F) shl 2) or (b2 shr 6)])
            out.append(ALPHABET[b2 and 0x3F])
        }
        return out.toString()
    }

    fun decode(text: String): ByteArray {
        if (text.isEmpty()) return ByteArray(0)
        val len = text.length
        if (len % 4 == 1) throw IllegalArgumentException("invalid length")

        var pad = 0
        if (text[len - 1] == '=') {
            pad++
            if (len >= 2 && text[len - 2] == '=') pad++
        }
        if (pad > 0 && len % 4 != 0) throw IllegalArgumentException("stray padding")

        val outLen = (len / 4) * 3 - pad + when {
            pad == 0 && len % 4 == 2 -> 1
            pad == 0 && len % 4 == 3 -> 2
            else -> 0
        }
        val out = ByteArray(outLen)
        var outPos = 0
        var buffer = 0
        var bits = 0
        for (i in 0 until len) {
            val c = text[i]
            val v = if (c == '=') {
                if (i < len - pad) throw IllegalArgumentException("stray padding")
                -1
            } else {
                val code = c.code
                if (code >= DECODE.size || DECODE[code] < 0) throw IllegalArgumentException("illegal character")
                DECODE[code]
            }
            if (v < 0) {
                // Padding: contributes zero bits, but must be in the trailing pad position only.
                buffer = buffer shl 6
            } else {
                buffer = (buffer shl 6) or v
            }
            bits += 6
            if (bits >= 8) {
                bits -= 8
                if (outPos < outLen) {
                    out[outPos++] = ((buffer shr bits) and 0xFF).toByte()
                }
                buffer = buffer and ((1 shl bits) - 1)
            }
        }
        if (outPos != outLen) throw IllegalArgumentException("bad encoding")
        return out
    }
}
