package flint.nfc

import java.nio.charset.StandardCharsets

/**
 * Kotlin conformance run against the S2 contract.
 * TEST-ONLY. Executed on the JVM; proves Kotlin semantics agree with the Java reference
 * and with the shared fixture vectors. No Android framework is involved.
 */
object ContractTests {
    private var pass = 0
    private var fail = 0

    private val TOKEN_A = unhex("000102030405060708090a0b0c0d0e0f")
    private val TOKEN_B = unhex("101112131415161718191a1b1c1d1e1f")

    private fun unhex(s: String): ByteArray =
        ByteArray(s.length / 2) { i -> s.substring(i * 2, i * 2 + 2).toInt(16).toByte() }

    private fun check(id: String, what: String, cond: Boolean) {
        if (cond) { pass++; println("PASS $id  $what") }
        else { fail++; println("FAIL $id  $what") }
    }

    private fun eq(id: String, what: String, expected: Any?, actual: Any?) =
        check(id, "$what (expected=$expected actual=$actual)", expected == actual)

    @JvmStatic
    fun main(args: Array<String>) {
        println("=== Kotlin conformance run (JVM, no Android, no NFC hardware) ===")

        // ---- fixtures: must match the Java reference byte-for-byte ----
        val fixtures = listOf(
            "000102030405060708090a0b0c0d0e0f" to "01000102030405060708090a0b0c0d0e0f00ea",
            "101112131415161718191a1b1c1d1e1f" to "01101112131415161718191a1b1c1d1e1f00bf",
            "ffffffffffffffffffffffffffffffff" to "01ffffffffffffffffffffffffffffffff00c2",
            "00112233445566778899aabbccddeeff" to "0100112233445566778899aabbccddeeff00ce",
        )
        fixtures.forEachIndexed { i, (tok, payload) ->
            eq("FIX-0${i + 1}", "fixture $i matches shared vector", payload, Contract.hex(Contract.encode(unhex(tok))))
        }

        // ---- D-16 CRC ----
        val kat = "123456789".toByteArray(StandardCharsets.US_ASCII)
        eq("KAT-01", "CRC-8/ATM check value for '123456789'", "f4", "%02x".format(Contract.crc8(kat)))
        eq("KAT-02", "table matches bitwise on check value", Contract.crc8(kat), Contract.crc8Table(kat))
        eq("KAT-03", "empty input is init value", 0, Contract.crc8(ByteArray(0)))
        var tableAgrees = true
        for (v in 0..255) {
            val b = byteArrayOf(v.toByte())
            if (Contract.crc8(b) != Contract.crc8Table(b)) { tableAgrees = false; break }
        }
        check("KAT-06", "table and bitwise agree on all 256 single-byte inputs", tableAgrees)

        // ---- payload ----
        val enc = Contract.encode(TOKEN_A)
        eq("P-01", "encoded length", 19, enc.size)
        eq("P-02", "version byte", 0x01, enc[0].toInt() and 0xFF)
        eq("P-03", "token at bytes 1..16", Contract.hex(TOKEN_A), Contract.hex(enc.copyOfRange(1, 17)))
        eq("P-04", "flags byte", 0x00, enc[17].toInt() and 0xFF)
        eq("P-05", "CRC over bytes 0..17", Contract.crc8(enc, 0, 18), enc[18].toInt() and 0xFF)
        val dec = Contract.decode(enc)
        check("P-06", "decode recovers token", dec is Contract.Decoded.Ok && Contract.hex(dec.token) == Contract.hex(TOKEN_A))
        eq("P-12", "version 0x02 rejected", "unsupported_version",
            (Contract.decode(enc.copyOf().also { it[0] = 0x02 }) as Contract.Decoded.Rejected).reason)
        val corrupt = enc.copyOf().also { it[5] = (it[5].toInt() xor 0x01).toByte() }
        eq("P-14", "single-bit corruption rejected", "bad_crc",
            (Contract.decode(corrupt) as Contract.Decoded.Rejected).reason)
        eq("P-15", "18 bytes rejected", "wrong_length",
            (Contract.decode(ByteArray(18)) as Contract.Decoded.Rejected).reason)
        val zeroTok = ByteArray(19).also { it[0] = 1; it[18] = Contract.crc8(it, 0, 18).toByte() }
        eq("P-16", "all-zero token rejected", "bad_token",
            (Contract.decode(zeroTok) as Contract.Decoded.Rejected).reason)
        val flagged = enc.copyOf().also { it[17] = 1; it[18] = Contract.crc8(it, 0, 18).toByte() }
        check("P-17", "v1 ignores flags", Contract.decode(flagged) is Contract.Decoded.Ok)

        // ---- D-16 corruption aggregate ----
        var accepted = 0
        for (bit in 0 until 19 * 8) {
            val bad = enc.copyOf()
            bad[bit / 8] = (bad[bit / 8].toInt() xor (1 shl (bit % 8))).toByte()
            if (Contract.decode(bad) is Contract.Decoded.Ok) accepted++
        }
        eq("BIT-01", "all 152 single-bit corruptions rejected", 0, accepted)

        var badLen = 0
        for (len in 0..30) {
            if (len == 19) continue
            if ((Contract.decode(enc.copyOf(len)) as? Contract.Decoded.Rejected)?.reason == "wrong_length") badLen++
        }
        eq("TRUNC-01", "lengths 0..30 except 19 rejected", 30, badLen)

        // ---- identifiers ----
        eq("I-01", "canonical token hex", "000102030405060708090a0b0c0d0e0f", Contract.canonicalTokenHex(TOKEN_A))
        eq("I-02", "uppercase normalised", "000102030405060708090a0b0c0d0e0f",
            Contract.canonicaliseTokenHex("000102030405060708090A0B0C0D0E0F"))
        eq("I-03", "31 chars rejected", null, Contract.canonicaliseTokenHex("0".repeat(31)))
        eq("I-05", "non-hex rejected", null, Contract.canonicaliseTokenHex("zz0102030405060708090a0b0c0d0e0f"))
        eq("I-06", "all-zero rejected", null, Contract.canonicaliseTokenHex("0".repeat(32)))

        // ---- D-19 Unicode scalars ----
        eq("U-01", "ASCII 7 scalars", 7, Contract.scalarCount("Bedroom"))
        eq("U-02", "emoji 1 scalar", 1, Contract.scalarCount("\uD83C\uDF19"))
        eq("U-03", "U+1D11E 1 scalar", 1, Contract.scalarCount("\uD834\uDD1E"))
        eq("U-04", "combining pair 2 scalars", 2, Contract.scalarCount("e\u0301"))
        eq("U-05", "lone high surrogate invalid", -1, Contract.scalarCount("\uD800"))
        eq("U-06", "lone low surrogate invalid", -1, Contract.scalarCount("\uDC00"))
        eq("U-12", "64 scalars accepted", null,
            Contract.validate(reg(TOKEN_A, "a".repeat(64), "g1")))
        eq("U-13", "65 scalars rejected", Contract.VErr.ALIAS_TOO_LONG,
            Contract.validate(reg(TOKEN_A, "a".repeat(65), "g1")))
        eq("U-14", "64 scalars that are 65 UTF-16 units accepted", null,
            Contract.validate(reg(TOKEN_A, "a".repeat(63) + "\uD83C\uDF19", "g1")))
        eq("U-15", "that alias is 65 UTF-16 units", 65, ("a".repeat(63) + "\uD83C\uDF19").length)
        eq("U-16", "65 scalars with emoji rejected", Contract.VErr.ALIAS_TOO_LONG,
            Contract.validate(reg(TOKEN_A, "a".repeat(64) + "\uD83C\uDF19", "g1")))
        eq("U-17", "newline rejected", Contract.VErr.ALIAS_CONTROL_CHARS,
            Contract.validate(reg(TOKEN_A, "bed\nroom", "g1")))
        eq("U-18", "NUL rejected", Contract.VErr.ALIAS_CONTROL_CHARS,
            Contract.validate(reg(TOKEN_A, "bed\u0000room", "g1")))
        eq("U-20", "whitespace-only is empty", Contract.VErr.ALIAS_EMPTY,
            Contract.validate(reg(TOKEN_A, "\t \n", "g1")))
        eq("U-21", "lone surrogate alias invalid", Contract.VErr.SCALAR_INVALID,
            Contract.validate(reg(TOKEN_A, "bed\uD800room", "g1")))
        eq("U-22", "combining mark alone accepted", null, Contract.validate(reg(TOKEN_A, "\u0301", "g1")))

        // ---- registry ----
        val r = Contract.Registry()
        eq("R-01", "add", null, r.add(reg(TOKEN_A, "Bedroom | Sleep", "g1")))
        eq("R-05", "duplicate refused", Contract.Registry.Err.DUPLICATE_TOKEN, r.add(reg(TOKEN_A, "x", "g2")))
        eq("R-03", "get returns alias", "Bedroom | Sleep", r.get(Contract.hex(TOKEN_A))?.alias)
        eq("R-11", "remove", true, r.remove(Contract.hex(TOKEN_A)))
        eq("R-12", "remove again false", false, r.remove(Contract.hex(TOKEN_A)))

        val r2 = Contract.Registry()
        r2.add(reg(TOKEN_A, "Bedroom | Sleep", "rule|1"))
        r2.add(reg(TOKEN_B, "Desk", "g2", enabled = false))
        val back = Contract.Registry.deserialise(r2.serialise())
        eq("R-21", "round trip size", 2, back.size())
        eq("R-22", "round trip alias delimiters", "Bedroom | Sleep", back.get(Contract.hex(TOKEN_A))?.alias)
        eq("R-23", "round trip enabled=false", false, back.get(Contract.hex(TOKEN_B))?.enabled)

        // ---- resolver ----
        val registry = Contract.Registry()
        registry.add(reg(TOKEN_A, "Bedroom", "g1"))
        val pa = Contract.encode(TOKEN_A)
        val pb = Contract.encode(TOKEN_B)
        val exists: (String) -> Boolean = { it == "g1" }
        eq("X-01", "execute", Contract.Decision.EXECUTE,
            Contract.resolve(pa, registry, exists, false, Contract.Debounce(2000), 0))
        eq("X-03", "unknown tag", Contract.Decision.NOOP_UNKNOWN,
            Contract.resolve(pb, registry, exists, false, Contract.Debounce(2000), 0))
        eq("X-04", "malformed", Contract.Decision.REJECT_MALFORMED,
            Contract.resolve(ByteArray(3), registry, exists, false, Contract.Debounce(2000), 0))
        eq("X-06", "deleted target", Contract.Decision.NOOP_DELETED_TARGET,
            Contract.resolve(pa, registry, { false }, false, Contract.Debounce(2000), 0))
        eq("X-07", "session active", Contract.Decision.NOOP_SESSION_ACTIVE,
            Contract.resolve(pa, registry, exists, true, Contract.Debounce(2000), 0))
        val dis = Contract.Registry().also { it.add(reg(TOKEN_A, "x", "g1", enabled = false)) }
        eq("X-05", "disabled", Contract.Decision.NOOP_DISABLED,
            Contract.resolve(pa, dis, exists, false, Contract.Debounce(2000), 0))

        // ---- D-08 debounce boundaries ----
        val d1 = Contract.Debounce(2000)
        eq("DEBB-01", "t=0 execute", Contract.Decision.EXECUTE, Contract.resolve(pa, registry, exists, false, d1, 0))
        eq("DEBB-02", "t=1999 suppressed", Contract.Decision.NOOP_DEBOUNCED,
            Contract.resolve(pa, registry, exists, false, d1, 1999))
        eq("DEBB-03", "t=2000 execute", Contract.Decision.EXECUTE, Contract.resolve(pa, registry, exists, false, d1, 2000))
        val d2 = Contract.Debounce(2000)
        Contract.resolve(pa, registry, exists, false, d2, 0)
        eq("DEBB-04", "t=2001 execute", Contract.Decision.EXECUTE, Contract.resolve(pa, registry, exists, false, d2, 2001))
        val d3 = Contract.Debounce(2000)
        Contract.resolve(pa, registry, exists, false, d3, 0)
        Contract.resolve(pa, registry, exists, false, d3, 1999)
        eq("DEBB-05", "suppression does not slide the window", Contract.Decision.EXECUTE,
            Contract.resolve(pa, registry, exists, false, d3, 2001))
        val d4 = Contract.Debounce(5000)
        Contract.resolve(pa, registry, exists, false, d4, 0)
        eq("DEBB-06", "configurable 5000: 4999 suppressed", Contract.Decision.NOOP_DEBOUNCED,
            Contract.resolve(pa, registry, exists, false, d4, 4999))
        eq("DEBB-07", "configurable 5000: 5000 execute", Contract.Decision.EXECUTE,
            Contract.resolve(pa, registry, exists, false, d4, 5000))

        // an unknown tag must not consume debounce state
        val d5 = Contract.Debounce(2000)
        Contract.resolve(pb, registry, exists, false, d5, 0)
        eq("X-11", "unknown tap does not debounce later valid tap", Contract.Decision.EXECUTE,
            Contract.resolve(pa, registry, exists, false, d5, 100))

        // ---- D-05 wire values ----
        val naive = Contract.decodeWire("gesture_2027", false)
        eq("L-02", "naive mapping loses the original", "unknown", naive?.mapped)
        check("L-03", "naive mapping is lossy", naive != null && !naive.lossless)
        val keep = Contract.decodeWire("gesture_2027", true)
        eq("L-04", "preserving mapping keeps the original", "gesture_2027", keep?.mapped)
        check("L-05", "preserving mapping is lossless", keep != null && keep.lossless)
        eq("L-06", "malformed never decodes", null, Contract.decodeWire("NFC", true))
        eq("L-07", "non-string never decodes", null, Contract.decodeWire(42, true))
        eq("D-03", "nfc is a known value", Contract.WireClass.KNOWN, Contract.classify("nfc"))
        eq("D-05", "future value classified FUTURE", Contract.WireClass.FUTURE, Contract.classify("gesture_2027"))

        // ---- forward compatibility ----
        val future = enc.copyOf().also { it[0] = 0x02; it[18] = Contract.crc8(it, 0, 18).toByte() }
        eq("F-01", "v2 payload rejected", Contract.Decision.REJECT_MALFORMED,
            Contract.resolve(future, registry, exists, false, Contract.Debounce(2000), 0))

        // ---- D-20 ambiguity guard ----
        eq("AMB-01", "exactly one match executes", Contract.Decision.EXECUTE,
            Contract.resolveWithTargets(pa, registry, listOf("g0", "g1", "g2"), false, Contract.Debounce(2000), 0))
        eq("AMB-02", "zero matches -> deleted", Contract.Decision.NOOP_DELETED_TARGET,
            Contract.resolveWithTargets(pa, registry, listOf("g0", "g2"), false, Contract.Debounce(2000), 0))
        eq("AMB-03", "two matches -> ambiguous", Contract.Decision.NOOP_AMBIGUOUS_TARGET,
            Contract.resolveWithTargets(pa, registry, listOf("g1", "g1"), false, Contract.Debounce(2000), 0))
        eq("AMB-04", "three matches -> ambiguous", Contract.Decision.NOOP_AMBIGUOUS_TARGET,
            Contract.resolveWithTargets(pa, registry, listOf("g1", "g1", "g1"), false, Contract.Debounce(2000), 0))
        eq("AMB-05", "ambiguous refused even though first match is usable", Contract.Decision.NOOP_AMBIGUOUS_TARGET,
            Contract.resolveWithTargets(pa, registry, listOf("g1", "g1"), false, null, 0))
        eq("AMB-08", "registration missing target refused", Contract.RegistrationTargetError.TARGET_MISSING,
            Contract.checkRegistrationTarget(listOf("g0"), "g1"))
        eq("AMB-10", "registration duplicate target refused", Contract.RegistrationTargetError.TARGET_AMBIGUOUS,
            Contract.checkRegistrationTarget(listOf("g1", "g1"), "g1"))
        eq("AMB-13", "prefix is not a match", Contract.TargetMatch.NONE,
            Contract.matchTarget(listOf("g1x", "G1"), "g1"))
        var anyExecuted = false
        for (n in 2..5) {
            if (Contract.resolveWithTargets(pa, registry, List(n) { "g1" }, false, Contract.Debounce(0), 0)
                == Contract.Decision.EXECUTE) { anyExecuted = true; break }
        }
        check("AMB-12", "no duplicate arrangement (2..5) can execute", !anyExecuted)

        // ---- D-21 id allocation ----
        eq("IDGEN-01", "free candidate returned", "aaaa0002",
            Contract.allocateGroupId(setOf("aaaa0001"), { "aaaa0002" }, 5))
        var idx = 0
        val seq = arrayOf("aaaa0001", "aaaa0001", "aaaa0003")
        eq("IDGEN-02", "collision triggers retry", "aaaa0003",
            Contract.allocateGroupId(setOf("aaaa0001", "aaaa0002"), { seq[idx++] }, 5))
        val existing = linkedSetOf("aaaa0001")
        val allocated = Contract.allocateGroupId(existing, { "aaaa0002" }, 5)
        check("IDGEN-05", "allocated id not in existing set", allocated !in existing)
        check("IDGEN-06", "8-hex format preserved", Contract.looksLikeLegacyIosGroupId(allocated))
        var threw = false
        try { Contract.allocateGroupId(setOf("aaaa0001"), { "aaaa0001" }, 3) }
        catch (e: IllegalStateException) { threw = true }
        check("IDGEN-08", "exhaustion throws", threw)

        println()
        println("=== KOTLIN RESULT: $pass passed, $fail failed (of ${pass + fail}) ===")
        if (fail > 0) kotlin.system.exitProcess(1)
    }

    private fun reg(token: ByteArray, alias: String, target: String, enabled: Boolean = true) =
        Contract.Registration(
            tokenHex = Contract.hex(token), alias = alias, targetId = target,
            enabled = enabled, createdAtMs = 1_700_000_000_000L
        )
}
