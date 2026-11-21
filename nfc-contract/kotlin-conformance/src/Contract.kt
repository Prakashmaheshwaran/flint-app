package flint.nfc

import java.util.Base64

/**
 * Kotlin conformance implementation of the Flint NFC S2 contract.
 * TEST-ONLY. Not production code, not wired into android-app, no dependencies.
 * Must agree with the Java reference and with nfc-contract/payload-vectors.txt.
 */
object Contract {
    const val MIME = "application/x-flint-nfc"
    const val VERSION: Byte = 0x01
    const val LEN = 19
    const val TOKEN_BYTES = 16
    const val MAX_ALIAS_SCALARS = 64

    // ---------------- CRC-8/ATM (poly 0x07, init 0x00, no reflect, no xorout) ----------------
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

    private val TABLE: IntArray = IntArray(256) { v ->
        var crc = v
        repeat(8) { crc = if ((crc and 0x80) != 0) ((crc shl 1) xor 0x07) and 0xFF else (crc shl 1) and 0xFF }
        crc and 0xFF
    }

    fun crc8Table(data: ByteArray, offset: Int = 0, length: Int = data.size): Int {
        var crc = 0x00
        for (i in offset until offset + length) crc = TABLE[(crc xor data[i].toInt()) and 0xFF]
        return crc and 0xFF
    }

    // ---------------- payload ----------------
    sealed interface Decoded {
        data class Ok(val token: ByteArray, val flags: Int) : Decoded
        data class Rejected(val reason: String) : Decoded
    }

    fun encode(token: ByteArray, flags: Int = 0): ByteArray {
        require(token.size == TOKEN_BYTES) { "token must be 16 bytes" }
        require(!token.all { it == 0.toByte() }) { "token must not be all zero" }
        require(flags == 0) { "v1 writers must write flags = 0" }
        val out = ByteArray(LEN)
        out[0] = VERSION
        token.copyInto(out, 1)
        out[17] = flags.toByte()
        out[18] = crc8(out, 0, 18).toByte()
        return out
    }

    fun decode(raw: ByteArray?): Decoded {
        if (raw == null || raw.size != LEN) return Decoded.Rejected("wrong_length")
        if (raw[0] != VERSION) return Decoded.Rejected("unsupported_version")
        val token = raw.copyOfRange(1, 17)
        if (token.all { it == 0.toByte() }) return Decoded.Rejected("bad_token")
        if (crc8(raw, 0, 18) != (raw[18].toInt() and 0xFF)) return Decoded.Rejected("bad_crc")
        return Decoded.Ok(token, raw[17].toInt() and 0xFF)
    }

    // ---------------- identifiers ----------------
    fun hex(b: ByteArray): String = b.joinToString("") { "%02x".format(it) }

    fun canonicalTokenHex(token: ByteArray?): String? {
        if (token == null || token.size != TOKEN_BYTES) return null
        if (token.all { it == 0.toByte() }) return null
        return hex(token)
    }

    fun canonicaliseTokenHex(s: String?): String? {
        val v = s?.trim()?.lowercase() ?: return null
        if (v.length != 32 || !v.all { it in "0123456789abcdef" }) return null
        if (v.all { it == '0' }) return null
        return v
    }

    /** D-19: Unicode SCALAR VALUES; -1 when the string holds an unpaired surrogate. */
    fun scalarCount(s: String?): Int {
        if (s == null) return -1
        var n = 0
        var i = 0
        while (i < s.length) {
            val c = s[i]
            when {
                Character.isHighSurrogate(c) -> {
                    if (i + 1 >= s.length || !Character.isLowSurrogate(s[i + 1])) return -1
                    i += 2
                }
                Character.isLowSurrogate(c) -> return -1
                else -> i += 1
            }
            n++
        }
        return n
    }

    // ---------------- registration ----------------
    data class Registration(
        val tokenHex: String,
        val alias: String,
        val targetId: String,
        val enabled: Boolean,
        val createdAtMs: Long,
        val uidHintHex: String? = null,
        val schemaVersion: Int = 1,
    )

    enum class VErr {
        TOKEN_INVALID, ALIAS_EMPTY, ALIAS_TOO_LONG, ALIAS_CONTROL_CHARS,
        SCALAR_INVALID, TARGET_EMPTY, UID_HINT_INVALID, SCHEMA_UNSUPPORTED
    }

    fun validate(r: Registration): VErr? {
        if (r.schemaVersion != 1) return VErr.SCHEMA_UNSUPPORTED
        if (canonicaliseTokenHex(r.tokenHex) == null) return VErr.TOKEN_INVALID
        if (r.alias.trim().isEmpty()) return VErr.ALIAS_EMPTY
        val scalars = scalarCount(r.alias)
        if (scalars < 0) return VErr.SCALAR_INVALID
        if (scalars > MAX_ALIAS_SCALARS) return VErr.ALIAS_TOO_LONG
        if (r.alias.any { it < ' ' || it == '\u007F' }) return VErr.ALIAS_CONTROL_CHARS
        if (r.targetId.trim().isEmpty()) return VErr.TARGET_EMPTY
        val uid = r.uidHintHex
        if (uid != null && (uid.length % 2 != 0 || uid.length > 14 || !uid.all { it in "0123456789abcdef" })) {
            return VErr.UID_HINT_INVALID
        }
        return null
    }

    class Registry {
        private val byToken = LinkedHashMap<String, Registration>()

        enum class Err { DUPLICATE_TOKEN, NOT_FOUND, INVALID_RECORD }

        fun add(r: Registration): Err? {
            if (validate(r) != null) return Err.INVALID_RECORD
            val k = canonicaliseTokenHex(r.tokenHex)!!
            if (byToken.containsKey(k)) return Err.DUPLICATE_TOKEN
            byToken[k] = r
            return null
        }
        fun get(tokenHex: String?): Registration? {
            val k = canonicaliseTokenHex(tokenHex) ?: return null
            return byToken[k]
        }
        fun remove(tokenHex: String?): Boolean {
            val k = canonicaliseTokenHex(tokenHex) ?: return false
            return byToken.remove(k) != null
        }
        fun size() = byToken.size
        fun all(): List<Registration> = byToken.values.toList()

        fun serialise(): String {
            val sb = StringBuilder("FLINT-NFC-REGISTRY\t1\n")
            byToken.values.sortedBy { it.tokenHex }.forEach { r ->
                sb.append(r.tokenHex).append('\t')
                    .append(b64(r.alias)).append('\t')
                    .append(b64(r.targetId)).append('\t')
                    .append(if (r.enabled) '1' else '0').append('\t')
                    .append(r.createdAtMs).append('\t')
                    .append(r.uidHintHex ?: "").append('\t')
                    .append(r.schemaVersion).append('\n')
            }
            return sb.toString()
        }

        companion object {
            private fun b64(s: String) = Base64.getUrlEncoder().withoutPadding().encodeToString(s.toByteArray())
            private fun unb64(s: String) = String(Base64.getUrlDecoder().decode(s))

            fun deserialise(text: String): Registry {
                val reg = Registry()
                val lines = text.split("\n")
                require(lines.isNotEmpty() && lines[0].startsWith("FLINT-NFC-REGISTRY")) { "bad header" }
                for (i in 1 until lines.size) {
                    if (lines[i].isEmpty()) continue
                    val f = lines[i].split("\t")
                    require(f.size == 7) { "bad record at line ${i + 1}" }
                    val r = Registration(f[0], unb64(f[1]), unb64(f[2]), f[3] == "1",
                        f[4].toLong(), f[5].ifEmpty { null }, f[6].toInt())
                    require(reg.add(r) == null) { "invalid record at line ${i + 1}" }
                }
                return reg
            }
        }
    }

    // ---------------- resolver ----------------
    enum class Decision {
        EXECUTE, NOOP_UNKNOWN, NOOP_DISABLED, NOOP_DELETED_TARGET,
        NOOP_DEBOUNCED, NOOP_SESSION_ACTIVE, NOOP_AMBIGUOUS_TARGET, REJECT_MALFORMED
    }

    // ---------------- D-20 ambiguity guard ----------------
    enum class TargetMatch { NONE, SINGLE, AMBIGUOUS }

    fun matchTarget(groupIds: List<String>?, targetId: String?): TargetMatch {
        if (groupIds == null || targetId == null) return TargetMatch.NONE
        val matches = groupIds.count { it == targetId }
        return when (matches) {
            0 -> TargetMatch.NONE
            1 -> TargetMatch.SINGLE
            else -> TargetMatch.AMBIGUOUS
        }
    }

    enum class RegistrationTargetError { TARGET_MISSING, TARGET_AMBIGUOUS }

    fun checkRegistrationTarget(groupIds: List<String>?, targetId: String?): RegistrationTargetError? =
        when (matchTarget(groupIds, targetId)) {
            TargetMatch.NONE -> RegistrationTargetError.TARGET_MISSING
            TargetMatch.AMBIGUOUS -> RegistrationTargetError.TARGET_AMBIGUOUS
            TargetMatch.SINGLE -> null
        }

    /** Same order as resolve(), but the target step refuses on 0 or >1 matches. No live fallback. */
    fun resolveWithTargets(
        rawPayload: ByteArray?,
        registry: Registry,
        groupIds: List<String>?,
        sessionActive: Boolean,
        debounce: Debounce?,
        nowMs: Long,
    ): Decision {
        val d = decode(rawPayload)
        if (d !is Decoded.Ok) return Decision.REJECT_MALFORMED
        val key = canonicalTokenHex(d.token) ?: return Decision.REJECT_MALFORMED
        val r = registry.get(key) ?: return Decision.NOOP_UNKNOWN
        if (!r.enabled) return Decision.NOOP_DISABLED
        when (matchTarget(groupIds, r.targetId)) {
            TargetMatch.NONE -> return Decision.NOOP_DELETED_TARGET
            TargetMatch.AMBIGUOUS -> return Decision.NOOP_AMBIGUOUS_TARGET
            TargetMatch.SINGLE -> Unit
        }
        if (debounce != null && debounce.suppressed(key, nowMs)) return Decision.NOOP_DEBOUNCED
        if (sessionActive) return Decision.NOOP_SESSION_ACTIVE
        debounce?.record(key, nowMs)
        return Decision.EXECUTE
    }

    // ---------------- D-21 id allocation ----------------
    fun interface IdSource { fun next(): String? }

    fun allocateGroupId(existing: Set<String>, source: IdSource, maxAttempts: Int): String {
        repeat(maxAttempts) {
            val candidate = source.next() ?: return@repeat
            if (candidate !in existing) return candidate
        }
        throw IllegalStateException("group id allocation exhausted after $maxAttempts attempts")
    }

    fun looksLikeLegacyIosGroupId(id: String?): Boolean =
        id != null && Regex("^[0-9a-f]{8}$").matches(id)

    class Debounce(val windowMs: Long) {
        private val lastTap = HashMap<String, Long>()
        fun suppressed(key: String, nowMs: Long): Boolean {
            val last = lastTap[key] ?: return false
            return nowMs - last < windowMs
        }
        fun record(key: String, nowMs: Long) { lastTap[key] = nowMs }
    }

    fun resolve(
        rawPayload: ByteArray?,
        registry: Registry,
        targetExists: (String) -> Boolean,
        sessionActive: Boolean,
        debounce: Debounce?,
        nowMs: Long,
    ): Decision {
        val d = decode(rawPayload)
        if (d !is Decoded.Ok) return Decision.REJECT_MALFORMED
        val key = canonicalTokenHex(d.token) ?: return Decision.REJECT_MALFORMED
        val r = registry.get(key) ?: return Decision.NOOP_UNKNOWN
        if (!r.enabled) return Decision.NOOP_DISABLED
        if (!targetExists(r.targetId)) return Decision.NOOP_DELETED_TARGET
        if (debounce != null && debounce.suppressed(key, nowMs)) return Decision.NOOP_DEBOUNCED
        if (sessionActive) return Decision.NOOP_SESSION_ACTIVE
        debounce?.record(key, nowMs)
        return Decision.EXECUTE
    }

    // ---------------- D-05 wire values ----------------
    enum class WireClass { KNOWN, FUTURE, MALFORMED }

    val KNOWN_SOURCES = setOf("manual", "preset", "shortcut", "pomodoro", "focus_filter", "legacy", "unknown", "nfc")
    private val WIRE_ID = Regex("^[a-z][a-z0-9_]{0,31}$")

    fun classify(raw: Any?): WireClass {
        if (raw !is String) return WireClass.MALFORMED
        if (raw.isEmpty()) return WireClass.MALFORMED
        if (!WIRE_ID.matches(raw)) return WireClass.MALFORMED
        return if (raw in KNOWN_SOURCES) WireClass.KNOWN else WireClass.FUTURE
    }

    data class WireValue(val raw: String, val cls: WireClass, val mapped: String) {
        val lossless: Boolean get() = raw == mapped
    }

    fun decodeWire(raw: Any?, preserveUnknown: Boolean): WireValue? {
        val cls = classify(raw)
        if (cls == WireClass.MALFORMED) return null
        val s = raw as String
        val mapped = if (cls == WireClass.FUTURE && !preserveUnknown) "unknown" else s
        return WireValue(s, cls, mapped)
    }
}
