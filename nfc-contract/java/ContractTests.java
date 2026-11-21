package flint.nfc;

import java.util.*;
import static flint.nfc.FlintNfcContract.*;

/**
 * S2 contract conformance suite.
 *
 * REAL, EXECUTED tests — but of the CONTRACT REFERENCE IMPLEMENTATION (Java), not of Android,
 * iOS, or any physical NFC behaviour. Runtime: `java -cp out ContractTests`.
 * Exit code 0 = all passed.
 */
public final class ContractTests {

    static int pass = 0, fail = 0;
    static final List<String> failures = new ArrayList<>();

    static final byte[] TOKEN_A = unhex("000102030405060708090a0b0c0d0e0f");
    static final byte[] TOKEN_B = unhex("101112131415161718191a1b1c1d1e1f");

    public static void main(String[] args) {
        if (args.length > 0 && args[0].equals("--emit")) { emitFixtures(); return; }

        System.out.println("=== Flint NFC S2 contract conformance suite (Java reference, no NFC hardware) ===");
        payloadTests();
        identifierTests();
        registryTests();
        resolverTests();
        debounceTests();
        wireClassTests();
        forwardCompatTests();
        crcKnownAnswerTests();
        corruptionTests();
        truncationTests();
        debounceBoundaryTests();
        unicodeTests();
        losslessTests();
        o2Tests();
        ambiguityTests();
        idAllocationTests();

        System.out.println();
        System.out.printf("=== RESULT: %d passed, %d failed (of %d) ===%n", pass, fail, pass + fail);
        if (fail > 0) { for (String f : failures) System.out.println("  FAILED: " + f); System.exit(1); }
    }

    // ------------------------------------------------------------ assertions

    static void ok(String id, String what, boolean cond) {
        if (cond) { pass++; System.out.printf("PASS %-6s %s%n", id, what); }
        else { fail++; failures.add(id + " " + what); System.out.printf("FAIL %-6s %s%n", id, what); }
    }
    static void eq(String id, String what, Object expected, Object actual) {
        boolean c = Objects.equals(expected, actual);
        if (c) { pass++; System.out.printf("PASS %-6s %s%n", id, what); }
        else { fail++; failures.add(id + " " + what + " expected=" + expected + " actual=" + actual);
               System.out.printf("FAIL %-6s %s expected=%s actual=%s%n", id, what, expected, actual); }
    }
    static void throwsPayload(String id, String what, byte[] in, PayloadError expected) {
        try {
            decode(in);
            fail++; failures.add(id + " " + what + " (no exception)");
            System.out.printf("FAIL %-6s %s (no exception)%n", id, what);
        } catch (PayloadException e) {
            eq(id, what, expected, e.error);
        }
    }

    // ------------------------------------------------------------ payload

    static void payloadTests() {
        byte[] enc = encode(TOKEN_A, 0);

        eq("P-01", "encoded length is 19", 19, enc.length);
        eq("P-02", "version byte is 0x01", 0x01, enc[0] & 0xFF);
        eq("P-03", "token occupies bytes 1..16", hex(TOKEN_A),
                hex(Arrays.copyOfRange(enc, 1, 17)));
        eq("P-04", "flags byte is 0x00", 0x00, enc[17] & 0xFF);
        eq("P-05", "CRC is CRC-8/ATM over bytes 0..17", crc8(enc, 0, 18), enc[18] & 0xFF);

        try {
            Payload p = decode(enc);
            eq("P-06", "decode recovers token", hex(TOKEN_A), p.tokenHex());
            eq("P-07", "decode recovers version", 1, p.version);
        } catch (PayloadException e) { fail("P-06", e.getMessage()); }

        throwsPayload("P-08", "reject 0 bytes", new byte[0], PayloadError.WRONG_LENGTH);
        throwsPayload("P-09", "reject 18 bytes", new byte[18], PayloadError.WRONG_LENGTH);
        throwsPayload("P-10", "reject 20 bytes", new byte[20], PayloadError.WRONG_LENGTH);
        throwsPayload("P-11", "reject null", null, PayloadError.WRONG_LENGTH);

        byte[] v2 = enc.clone(); v2[0] = 0x02; v2[18] = (byte) crc8(v2, 0, 18);
        throwsPayload("P-12", "reject version 0x02 (never reinterpreted)", v2, PayloadError.UNSUPPORTED_VERSION);

        byte[] v0 = enc.clone(); v0[0] = 0x00; v0[18] = (byte) crc8(v0, 0, 18);
        throwsPayload("P-13", "reject version 0x00", v0, PayloadError.UNSUPPORTED_VERSION);

        byte[] corrupt = enc.clone(); corrupt[5] ^= 0x01;
        throwsPayload("P-14", "reject single-bit corruption via CRC", corrupt, PayloadError.BAD_CRC);

        byte[] ascii = new byte[19];
        for (int i = 0; i < 19; i++) ascii[i] = (byte) ('A' + (i % 26));
        throwsPayload("P-15", "reject arbitrary ASCII bytes (wrong version/CRC)", ascii, PayloadError.UNSUPPORTED_VERSION);

        byte[] zeroTok = new byte[19];
        zeroTok[0] = 0x01;
        zeroTok[18] = (byte) crc8(zeroTok, 0, 18);
        throwsPayload("P-16", "reject all-zero token (uninitialised buffer)", zeroTok, PayloadError.BAD_TOKEN);

        // Flags: v1 readers ignore them; a nonzero flag with a valid CRC still decodes.
        byte[] flagged = enc.clone(); flagged[17] = 0x01; flagged[18] = (byte) crc8(flagged, 0, 18);
        try {
            Payload p = decode(flagged);
            eq("P-17", "v1 ignores flags (forward-compatible)", 1, p.flags);
        } catch (PayloadException e) { fail("P-17", e.getMessage()); }

        try { encode(new byte[15], 0); fail("P-18", "encode rejects 15-byte token");
        } catch (IllegalArgumentException e) { ok("P-18", "encode rejects 15-byte token", true); }

        try { encode(TOKEN_A, 1); fail("P-19", "encode rejects nonzero flags");
        } catch (IllegalArgumentException e) { ok("P-19", "encode rejects nonzero flags", true); }

        try { encode(new byte[16], 0); fail("P-20", "encode rejects all-zero token");
        } catch (IllegalArgumentException e) { ok("P-20", "encode rejects all-zero token", true); }

        ok("P-21", "two different tokens encode differently", !Arrays.equals(encode(TOKEN_A, 0), encode(TOKEN_B, 0)));
    }

    // ------------------------------------------------------------ identifiers

    static void identifierTests() {
        eq("I-01", "canonical token hex is lowercase 32 chars",
                "000102030405060708090a0b0c0d0e0f", canonicalTokenHex(TOKEN_A));
        eq("I-02", "uppercase input is canonicalised",
                "000102030405060708090a0b0c0d0e0f", canonicaliseTokenHex("000102030405060708090A0B0C0D0E0F"));
        eq("I-03", "31-char token rejected", null, canonicaliseTokenHex("000102030405060708090a0b0c0d0e0"));
        eq("I-04", "33-char token rejected", null, canonicaliseTokenHex("000102030405060708090a0b0c0d0e0f1"));
        eq("I-05", "non-hex rejected", null, canonicaliseTokenHex("zz0102030405060708090a0b0c0d0e0f"));
        eq("I-06", "all-zero token rejected", null, canonicaliseTokenHex("00000000000000000000000000000000"));
        eq("I-07", "null token rejected", null, canonicaliseTokenHex(null));

        ok("I-08", "UID hint optional (null ok)", isValidUidHint(null));
        ok("I-09", "7-byte UID hint accepted", isValidUidHint("04a1b2c3d4e5f6"));
        ok("I-10", "8-byte UID hint rejected", !isValidUidHint("04a1b2c3d4e5f6a7"));
        ok("I-11", "odd-length UID hint rejected", !isValidUidHint("04a1b"));
        ok("I-12", "non-hex UID hint rejected", !isValidUidHint("04a1b2c3d4e5g6"));
    }

    // ------------------------------------------------------------ registry

    static Registration reg(byte[] token, String alias, String target, boolean enabled) {
        return new Registration(hex(token), alias, target, enabled, 1_700_000_000_000L, null, 1);
    }

    static void registryTests() {
        Registry r = new Registry();
        eq("R-01", "add valid registration", null, r.add(reg(TOKEN_A, "Bedroom Sleep", "rule-1", true)));
        eq("R-02", "size after add", 1, r.size());
        eq("R-03", "get by canonical token returns alias", "Bedroom Sleep", r.get(hex(TOKEN_A)).alias);
        eq("R-04", "get with uppercase token normalises", "Bedroom Sleep",
                r.get(hex(TOKEN_A).toUpperCase(Locale.ROOT)).alias);
        eq("R-05", "duplicate token refused", RegistryError.DUPLICATE_TOKEN,
                r.add(reg(TOKEN_A, "Other", "rule-2", true)));
        eq("R-06", "second distinct token accepted", null, r.add(reg(TOKEN_B, "Desk", "rule-2", true)));
        eq("R-07", "size after second add", 2, r.size());

        eq("R-08", "reassign replaces mapping", null, r.reassign(hex(TOKEN_A), reg(TOKEN_A, "Bedroom", "rule-3", true)));
        eq("R-09", "reassign changed target", "rule-3", r.get(hex(TOKEN_A)).targetId);
        eq("R-10", "reassign unknown token refused", RegistryError.NOT_FOUND,
                r.reassign("ffffffffffffffffffffffffffffffff", reg(TOKEN_A, "x", "y", true)));

        eq("R-11", "remove existing token", true, r.remove(hex(TOKEN_A)));
        eq("R-12", "remove again is false", false, r.remove(hex(TOKEN_A)));
        eq("R-13", "size after remove", 1, r.size());

        // validation
        eq("R-14", "empty alias rejected", ValidationError.ALIAS_EMPTY, validate(reg(TOKEN_A, "   ", "t", true)));
        StringBuilder longAlias = new StringBuilder();
        for (int i = 0; i < 65; i++) longAlias.append('a');
        eq("R-15", "65-char alias rejected", ValidationError.ALIAS_TOO_LONG,
                validate(reg(TOKEN_A, longAlias.toString(), "t", true)));
        eq("R-16", "control char in alias rejected", ValidationError.ALIAS_CONTROL_CHARS,
                validate(reg(TOKEN_A, "bed\nroom", "t", true)));
        eq("R-17", "empty target rejected", ValidationError.TARGET_EMPTY, validate(reg(TOKEN_A, "a", " ", true)));
        eq("R-18", "bad token in record rejected", ValidationError.TOKEN_INVALID,
                validate(new Registration("abc", "a", "t", true, 0, null, 1)));
        eq("R-19", "bad UID hint rejected", ValidationError.UID_HINT_INVALID,
                validate(new Registration(hex(TOKEN_A), "a", "t", true, 0, "zz", 1)));
        eq("R-20", "unsupported record schema rejected", ValidationError.SCHEMA_UNSUPPORTED,
                validate(new Registration(hex(TOKEN_A), "a", "t", true, 0, null, 2)));

        // serialisation round trip
        Registry r2 = new Registry();
        eq("R-20a", "alias with pipes is valid (delimiter safety)", null,
                r2.add(reg(TOKEN_A, "Bedroom | Sleep", "rule|1", true)));
        eq("R-20b", "second record added", null, r2.add(reg(TOKEN_B, "Desk", "rule-2", false)));
        String wire = r2.serialise();
        Registry back = Registry.deserialise(wire);
        eq("R-21", "serialise/deserialise preserves size", 2, back.size());
        eq("R-22", "round trip preserves alias with delimiters", "Bedroom | Sleep",
                back.get(hex(TOKEN_A)).alias);
        eq("R-22b", "round trip preserves targetId with delimiters", "rule|1",
                back.get(hex(TOKEN_A)).targetId);
        eq("R-23", "round trip preserves enabled=false", false, back.get(hex(TOKEN_B)).enabled);
        eq("R-24", "round trip preserves targetId", "rule-2", back.get(hex(TOKEN_B)).targetId);
        eq("R-24b", "tab in alias is rejected (control character)", ValidationError.ALIAS_CONTROL_CHARS,
                validate(reg(TOKEN_A, "bed\troom", "t", true)));
        eq("R-25", "serialisation is deterministic", wire, r2.serialise());
        try {
            Registry.deserialise("GARBAGE\n");
            fail("R-26", "bad header rejected");
        } catch (IllegalArgumentException e) { ok("R-26", "bad header rejected", true); }
    }

    // ------------------------------------------------------------ resolver

    static TargetLookup targets(String... ids) {
        Set<String> s = new HashSet<>(Arrays.asList(ids));
        return s::contains;
    }

    static void resolverTests() {
        byte[] pa = encode(TOKEN_A, 0);
        byte[] pb = encode(TOKEN_B, 0);

        Registry r = new Registry();
        r.add(reg(TOKEN_A, "Bedroom", "rule-1", true));

        Debounce d = new Debounce(2000);
        eq("X-01", "registered, enabled, target exists -> EXECUTE",
                Decision.EXECUTE, resolve(pa, r, targets("rule-1"), false, d, 0).decision);
        eq("X-02", "target id returned", "rule-1", resolve(pa, r, targets("rule-1"), false, d, 5000).targetId);

        Debounce d2 = new Debounce(2000);
        eq("X-03", "unknown token -> NOOP_UNKNOWN",
                Decision.NOOP_UNKNOWN, resolve(pb, r, targets("rule-1"), false, d2, 0).decision);

        Debounce d3 = new Debounce(2000);
        eq("X-04", "malformed -> REJECT_MALFORMED",
                Decision.REJECT_MALFORMED, resolve(new byte[3], r, targets("rule-1"), false, d3, 0).decision);

        Registry rDis = new Registry();
        rDis.add(reg(TOKEN_A, "Bedroom", "rule-1", false));
        eq("X-05", "disabled registration -> NOOP_DISABLED",
                Decision.NOOP_DISABLED, resolve(pa, rDis, targets("rule-1"), false, new Debounce(2000), 0).decision);

        eq("X-06", "deleted target -> NOOP_DELETED_TARGET",
                Decision.NOOP_DELETED_TARGET, resolve(pa, r, targets("other"), false, new Debounce(2000), 0).decision);

        eq("X-07", "session active -> NOOP_SESSION_ACTIVE",
                Decision.NOOP_SESSION_ACTIVE, resolve(pa, r, targets("rule-1"), true, new Debounce(2000), 0).decision);

        Debounce d4 = new Debounce(2000);
        resolve(pa, r, targets("rule-1"), false, d4, 0);
        eq("X-08", "duplicate inside window -> NOOP_DEBOUNCED",
                Decision.NOOP_DEBOUNCED, resolve(pa, r, targets("rule-1"), false, d4, 500).decision);
        eq("X-09", "after window -> EXECUTE",
                Decision.EXECUTE, resolve(pa, r, targets("rule-1"), false, d4, 2100).decision);

        // different tag is not suppressed by another tag's window
        Registry rTwo = new Registry();
        rTwo.add(reg(TOKEN_A, "A", "rule-1", true));
        rTwo.add(reg(TOKEN_B, "B", "rule-2", true));
        Debounce d5 = new Debounce(2000);
        resolve(pa, rTwo, targets("rule-1", "rule-2"), false, d5, 0);
        eq("X-10", "different token inside window -> EXECUTE",
                Decision.EXECUTE, resolve(pb, rTwo, targets("rule-1", "rule-2"), false, d5, 300).decision);

        // unknown tag must not consume debounce state for a later valid tap
        Debounce d6 = new Debounce(2000);
        resolve(pb, r, targets("rule-1"), false, d6, 0);            // unknown
        eq("X-11", "unknown tap does not debounce a later valid tap",
                Decision.EXECUTE, resolve(pa, r, targets("rule-1"), false, d6, 100).decision);

        // ordering: state checks precede debounce
        Debounce d7 = new Debounce(2000);
        eq("X-12", "disabled reported before debounce",
                Decision.NOOP_DISABLED, resolve(pa, rDis, targets("rule-1"), false, d7, 0).decision);
        Debounce d8 = new Debounce(2000);
        resolve(pa, r, targets("rule-1"), false, d8, 0);
        eq("X-13", "malformed reported before debounce",
                Decision.REJECT_MALFORMED, resolve(new byte[2], r, targets("rule-1"), false, d8, 10).decision);
        eq("X-14", "deleted target reported before debounce",
                Decision.NOOP_DELETED_TARGET, resolve(pa, r, targets("none"), false, d8, 20).decision);

        // session-active is checked before execution even if debounce would allow
        Debounce d9 = new Debounce(0);
        eq("X-15", "zero window still enforces session-active",
                Decision.NOOP_SESSION_ACTIVE, resolve(pa, r, targets("rule-1"), true, d9, 9999).decision);
    }

    static void debounceTests() {
        Debounce d = new Debounce(2000);
        ok("DEB-01", "first tap not suppressed", !d.isSuppressed("k", 1000));
        d.record("k", 1000);
        ok("DEB-02", "tap at +1 suppressed", d.isSuppressed("k", 1999));
        ok("DEB-03", "tap at window boundary not suppressed", !d.isSuppressed("k", 3000));
        ok("DEB-04", "other key unaffected", !d.isSuppressed("other", 1000));
        d.clear();
        ok("DEB-05", "clear resets state", !d.isSuppressed("k", 1000));
    }

    // ------------------------------------------------------------ D-05 classifier

    static void wireClassTests() {
        eq("D-01", "known: manual", WireClass.KNOWN, classifySource("manual"));
        eq("D-02", "known: focus_filter", WireClass.KNOWN, classifySource("focus_filter"));
        eq("D-03", "known: nfc (new)", WireClass.KNOWN, classifySource("nfc"));
        eq("D-04", "known: unknown", WireClass.KNOWN, classifySource("unknown"));
        eq("D-05", "future well-formed value tolerated", WireClass.FUTURE, classifySource("gesture_2027"));
        eq("D-06", "uppercase value is malformed", WireClass.MALFORMED, classifySource("NFC"));
        eq("D-07", "empty string is malformed", WireClass.MALFORMED, classifySource(""));
        eq("D-08", "leading digit is malformed", WireClass.MALFORMED, classifySource("9nfc"));
        eq("D-09", "space is malformed", WireClass.MALFORMED, classifySource("nfc tag"));
        eq("D-10", "non-string is malformed", WireClass.MALFORMED, classifySource(42));
        eq("D-11", "null is malformed", WireClass.MALFORMED, classifySource(null));
        eq("D-12", "over-long identifier is malformed", WireClass.MALFORMED,
                classifySource("a2345678901234567890123456789012x"));
        ok("D-13", "classifier never throws on hostile input",
                safeClassify(new Object[]{null, 3.14, new int[]{1}, "", "NFC", "ok_value"}));
    }

    static boolean safeClassify(Object[] inputs) {
        try { for (Object o : inputs) classifySource(o); return true; }
        catch (Throwable t) { return false; }
    }

    // ------------------------------------------------------------ forward compatibility

    static void forwardCompatTests() {
        // A payload written by a hypothetical v2 must never be executed by a v1 reader.
        byte[] enc = encode(TOKEN_A, 0);
        byte[] future = enc.clone();
        future[0] = 0x02;
        future[18] = (byte) crc8(future, 0, 18);
        Registry r = new Registry();
        r.add(reg(TOKEN_A, "A", "rule-1", true));
        eq("F-01", "v2 payload is rejected, not executed",
                Decision.REJECT_MALFORMED, resolve(future, r, targets("rule-1"), false, new Debounce(2000), 0).decision);

        // Token bytes are opaque: any 16-byte non-zero value is a legal identifier.
        byte[] edge = new byte[16]; for (int i = 0; i < 16; i++) edge[i] = (byte) 0xFF;
        ok("F-02", "all-0xFF token is legal", canonicalTokenHex(edge) != null);

        // Registry from a *newer* schema version is not silently accepted.
        String newer = "FLINT-NFC-REGISTRY\t1\n" + hex(TOKEN_A) + "\t" + "QQ\t" + "QQ\t1\t0\t\t2\n";
        try {
            Registry.deserialise(newer);
            fail("F-03", "newer record schema rejected on load");
        } catch (IllegalArgumentException e) { ok("F-03", "newer record schema rejected on load", true); }
    }

    // ------------------------------------------------------------ D-05 O2 dual-field

    static void o2Tests() {
        // 1. Known value, no preserved wire: canonical, field omitted.
        AuthoritySource m = decodeAuthoritySource("manual", null);
        eq("O2-01", "known value keeps its typed view", SourceView.MANUAL, m.typed);
        eq("O2-02", "known value omits sourceWire", null, m.sourceWireField());

        AuthoritySource n = decodeAuthoritySource("nfc", null);
        eq("O2-03", "nfc decodes to NFC", SourceView.NFC, n.typed);

        // 2. Future value: typed degrades to UNKNOWN, raw is preserved.
        AuthoritySource f = decodeAuthoritySource("unknown", "gesture_2027");
        eq("O2-04", "future value degrades to UNKNOWN", SourceView.UNKNOWN, f.typed);
        eq("O2-05", "future value is preserved verbatim", "gesture_2027", f.sourceWireField());
        eq("O2-06", "history provenance is the preserved value", "gesture_2027", f.provenance());
        eq("O2-07", "required source field stays a known token", "unknown", f.sourceField());

        // 3. Round trip is lossless.
        AuthoritySource again = decodeAuthoritySource(f.sourceField(), f.sourceWireField());
        eq("O2-08", "round trip keeps the typed view", SourceView.UNKNOWN, again.typed);
        eq("O2-09", "round trip keeps the original value", "gesture_2027", again.sourceWireField());

        // 4. Inconsistency is corruption, not a variant.
        try {
            decodeAuthoritySource("manual", "gesture_2027");
            fail("O2-10", "inconsistent source/sourceWire is rejected");
        } catch (IllegalArgumentException e) { ok("O2-10", "inconsistent source/sourceWire is rejected", true); }

        try {
            decodeAuthoritySource("shortcut", "manual");
            fail("O2-11", "two different known values are rejected");
        } catch (IllegalArgumentException e) { ok("O2-11", "two different known values are rejected", true); }

        // 5. Malformed data still fails closed.
        try {
            decodeAuthoritySource("NFC", null);
            fail("O2-12", "malformed source rejected");
        } catch (IllegalArgumentException e) { ok("O2-12", "malformed source rejected", true); }

        try {
            decodeAuthoritySource("unknown", "9nfc");
            fail("O2-13", "malformed sourceWire rejected");
        } catch (IllegalArgumentException e) { ok("O2-13", "malformed sourceWire rejected", true); }

        // 6. Redundant field is canonicalised away.
        AuthoritySource red = decodeAuthoritySource("manual", "manual");
        eq("O2-14", "redundant sourceWire dropped", null, red.sourceWireField());

        // 7. Existing data (no preserved field) remains compatible.
        boolean legacyOk = true;
        for (String s : new String[]{"manual", "preset", "shortcut", "pomodoro", "focus_filter", "legacy", "unknown"}) {
            AuthoritySource v = decodeAuthoritySource(s, null);
            if (v.sourceWireField() != null || !wireName(v.typed).equals(s)) { legacyOk = false; break; }
        }
        ok("O2-15", "all legacy records decode and re-encode unchanged", legacyOk);

        // 8. A future value can never become a known typed value.
        boolean neverKnown = true;
        for (String s : new String[]{"gesture_2027", "nfc_v2", "a", "zzz"}) {
            if (decodeAuthoritySource("unknown", s).typed != SourceView.UNKNOWN) { neverKnown = false; break; }
        }
        ok("O2-16", "future values only ever map to UNKNOWN", neverKnown);

        // 9. Provenance is not authorization: the type exposes no permission surface.
        ok("O2-17", "AuthoritySource exposes only typed/wire/provenance (no grant, no permission)",
                m.getClass().getDeclaredFields().length == 3);
    }

    // ------------------------------------------------------------ D-20 ambiguity guard

    static void ambiguityTests() {
        byte[] pa = encode(TOKEN_A, 0);
        Registry registry = new Registry();
        registry.add(reg(TOKEN_A, "Bedroom", "g1", true));

        // exactly one match -> normal resolution
        eq("AMB-01", "exactly one match executes", Decision.EXECUTE,
                resolveWithTargets(pa, registry, Arrays.asList("g0", "g1", "g2"), false,
                        new Debounce(2000), 0).decision);

        // zero matches -> deleted target
        eq("AMB-02", "zero matches -> deleted target", Decision.NOOP_DELETED_TARGET,
                resolveWithTargets(pa, registry, Arrays.asList("g0", "g2"), false,
                        new Debounce(2000), 0).decision);

        // duplicates -> ambiguous, never "first match"
        eq("AMB-03", "two matches -> ambiguous", Decision.NOOP_AMBIGUOUS_TARGET,
                resolveWithTargets(pa, registry, Arrays.asList("g1", "g1"), false,
                        new Debounce(2000), 0).decision);
        eq("AMB-04", "three matches -> ambiguous", Decision.NOOP_AMBIGUOUS_TARGET,
                resolveWithTargets(pa, registry, Arrays.asList("g1", "g1", "g1"), false,
                        new Debounce(2000), 0).decision);

        // the exact failure mode we are guarding: the FIRST duplicate looks perfectly valid
        eq("AMB-05", "ambiguous is refused even though the first match would be usable",
                Decision.NOOP_AMBIGUOUS_TARGET,
                resolveWithTargets(pa, registry, Arrays.asList("g1", "g1"), false, null, 0).decision);

        // ambiguity outranks debounce and session state (state checks precede side effects)
        Debounce d = new Debounce(2000);
        d.record(canonicalTokenHex(TOKEN_A), 0);
        eq("AMB-06", "ambiguity reported before debounce", Decision.NOOP_AMBIGUOUS_TARGET,
                resolveWithTargets(pa, registry, Arrays.asList("g1", "g1"), false, d, 10).decision);
        eq("AMB-07", "ambiguity reported before session-active", Decision.NOOP_AMBIGUOUS_TARGET,
                resolveWithTargets(pa, registry, Arrays.asList("g1", "g1"), true, new Debounce(2000), 0).decision);

        // registration / reassignment gate
        eq("AMB-08", "registration with missing target refused", RegistrationTargetError.TARGET_MISSING,
                checkRegistrationTarget(Arrays.asList("g0"), "g1"));
        eq("AMB-09", "registration with one match accepted", null,
                checkRegistrationTarget(Arrays.asList("g0", "g1"), "g1"));
        eq("AMB-10", "registration with duplicate target refused", RegistrationTargetError.TARGET_AMBIGUOUS,
                checkRegistrationTarget(Arrays.asList("g1", "g1"), "g1"));
        eq("AMB-11", "reassignment uses the same gate", RegistrationTargetError.TARGET_AMBIGUOUS,
                checkRegistrationTarget(Arrays.asList("g1", "g1", "g2"), "g1"));

        // exhaustive: no duplicate arrangement can ever produce an execution
        boolean anyExecuted = false;
        for (int n = 2; n <= 5; n++) {
            java.util.List<String> dup = new java.util.ArrayList<>();
            for (int i = 0; i < n; i++) dup.add("g1");
            if (resolveWithTargets(pa, registry, dup, false, new Debounce(0), 0).decision == Decision.EXECUTE) {
                anyExecuted = true;
                break;
            }
        }
        ok("AMB-12", "no duplicate arrangement (2..5) can ever execute", !anyExecuted);

        // matching is exact, not prefix/substring
        eq("AMB-13", "prefix is not a match", Decision.NOOP_DELETED_TARGET,
                resolveWithTargets(pa, registry, Arrays.asList("g1x", "xg1"), false,
                        new Debounce(2000), 0).decision);
        eq("AMB-14", "matchTarget counts exact equality only", TargetMatch.NONE,
                matchTarget(Arrays.asList("g1x", "G1"), "g1"));
    }

    // ------------------------------------------------------------ D-21 id allocation

    static void idAllocationTests() {
        // deterministic source: returns the given sequence, then throws
        final int[] cursor = {0};

        // 1. no collision -> first candidate
        cursor[0] = 0;
        String first = allocateGroupId(new LinkedHashSet<>(Arrays.asList("aaaa0001")),
                () -> new String[]{"aaaa0002"}[0], 5);
        eq("IDGEN-01", "free candidate is returned immediately", "aaaa0002", first);

        // 2. collision -> retry until free
        cursor[0] = 0;
        String[] seq = {"aaaa0001", "aaaa0001", "aaaa0003"};
        String allocated = allocateGroupId(new LinkedHashSet<>(Arrays.asList("aaaa0001", "aaaa0002")),
                () -> seq[cursor[0]++], 5);
        eq("IDGEN-02", "collision triggers retry", "aaaa0003", allocated);
        eq("IDGEN-03", "retry stopped at the first free candidate", 3, cursor[0]);

        // 3. existing ids are never mutated or reused
        LinkedHashSet<String> existing = new LinkedHashSet<>(Arrays.asList("aaaa0001", "aaaa0002"));
        LinkedHashSet<String> snapshot = new LinkedHashSet<>(existing);
        cursor[0] = 0;
        String[] seq2 = {"aaaa0002", "aaaa0009"};
        String allocated2 = allocateGroupId(existing, () -> seq2[cursor[0]++], 5);
        eq("IDGEN-04", "existing set unchanged", snapshot, existing);
        ok("IDGEN-05", "allocated id is not in the existing set", !existing.contains(allocated2));

        // 4. legacy 8-hex shape is preserved
        ok("IDGEN-06", "allocated id keeps the 8-hex format", looksLikeLegacyIosGroupId(allocated2));
        ok("IDGEN-07", "a legacy id is recognised", looksLikeLegacyIosGroupId("deadbeef"));

        // 5. exhaustion is explicit, never a silent overwrite
        try {
            String[] always = {"aaaa0001"};
            allocateGroupId(new LinkedHashSet<>(Arrays.asList("aaaa0001")), () -> always[0], 3);
            fail("IDGEN-08", "exhaustion throws");
        } catch (IllegalStateException e) { ok("IDGEN-08", "exhaustion throws", true); }

        // 6. a null candidate is skipped, not accepted
        cursor[0] = 0;
        String[] withNull = {null, "aaaa0004"};
        eq("IDGEN-09", "null candidate skipped", "aaaa0004",
                allocateGroupId(new LinkedHashSet<>(), () -> withNull[cursor[0]++], 5));

        // 7. deterministic replay: same seed sequence, same result
        String[] a = {"aaaa0001", "aaaa0002"};
        String[] b = {"aaaa0001", "aaaa0002"};
        final int[] ci = {0}, cj = {0};
        String r1 = allocateGroupId(new LinkedHashSet<>(Arrays.asList("aaaa0001")), () -> a[ci[0]++], 5);
        String r2 = allocateGroupId(new LinkedHashSet<>(Arrays.asList("aaaa0001")), () -> b[cj[0]++], 5);
        eq("IDGEN-10", "allocation is deterministic for the same sequence", r1, r2);
    }

    // ------------------------------------------------------------ helpers

    // ------------------------------------------------------------ D-16 CRC known-answer

    static void crcKnownAnswerTests() {
        byte[] check = "123456789".getBytes(java.nio.charset.StandardCharsets.US_ASCII);

        // The published check value for CRC-8/ATM (poly 0x07, init 0x00, RefIn/RefOut false,
        // XorOut 0x00) over ASCII "123456789" is 0xF4. This is an external known-answer test.
        eq("KAT-01", "CRC-8/ATM check value for '123456789' is 0xF4",
                "f4", String.format("%02x", crc8(check, 0, check.length)));
        eq("KAT-02", "table implementation agrees with bitwise on the check value",
                crc8(check, 0, check.length), crc8Table(check, 0, check.length));

        // Empty input exercises init = 0x00.
        eq("KAT-03", "empty input yields init value 0x00", 0, crc8(new byte[0], 0, 0));

        // Single zero byte: poly path from 0x00.
        eq("KAT-04", "single 0x00 byte", 0, crc8(new byte[]{0x00}, 0, 1));
        // Single 0x01 byte: known CRC-8/ATM intermediate (shift chain).
        eq("KAT-05", "single 0x01 byte", 0x07, crc8(new byte[]{0x01}, 0, 1));

        // Algorithm cross-check over every possible single byte value.
        boolean allAgree = true;
        for (int v = 0; v < 256; v++) {
            byte[] b = new byte[]{(byte) v};
            if (crc8(b, 0, 1) != crc8Table(b, 0, 1)) { allAgree = false; break; }
        }
        ok("KAT-06", "bitwise and table agree for all 256 single-byte inputs", allAgree);

        // Cross-check on the four published fixture payloads (bytes 0..17).
        boolean fixturesAgree = true;
        for (String tok : new String[]{
                "000102030405060708090a0b0c0d0e0f", "101112131415161718191a1b1c1d1e1f",
                "ffffffffffffffffffffffffffffffff", "00112233445566778899aabbccddeeff"}) {
            byte[] p = encode(unhex(tok), 0);
            if (crc8(p, 0, 18) != crc8Table(p, 0, 18)) { fixturesAgree = false; break; }
        }
        ok("KAT-07", "both implementations agree on all published fixtures", fixturesAgree);
    }

    // ------------------------------------------------------------ D-16 corruption

    static void corruptionTests() {
        byte[] enc = encode(TOKEN_A, 0);
        int accepted = 0;
        List<String> acceptedBits = new ArrayList<>();
        for (int bit = 0; bit < enc.length * 8; bit++) {
            byte[] bad = enc.clone();
            bad[bit / 8] ^= (byte) (1 << (bit % 8));
            try {
                decode(bad);
                accepted++;
                acceptedBits.add("bit" + bit);
            } catch (PayloadException expected) { /* rejected, as required */ }
        }
        eq("BIT-01", "all 152 single-bit corruptions rejected",
                "0 accepted", accepted + " accepted" + (acceptedBits.isEmpty() ? "" : " " + acceptedBits));

        // Byte-level corruption: every byte position flipped with 0xFF at least once.
        int byteAccepted = 0;
        for (int i = 0; i < enc.length; i++) {
            byte[] bad = enc.clone();
            bad[i] ^= (byte) 0xFF;
            try { decode(bad); byteAccepted++; } catch (PayloadException expected) { }
        }
        eq("BIT-02", "all 19 full-byte corruptions rejected", "0 accepted", byteAccepted + " accepted");

        // A corrupted version byte is classified as a version problem, never reinterpreted.
        byte[] vbad = enc.clone(); vbad[0] = 0x03; vbad[18] = (byte) crc8(vbad, 0, 18);
        throwsPayload("BIT-03", "version 0x03 rejected as unsupported", vbad, PayloadError.UNSUPPORTED_VERSION);

        // Corrupting the CRC field alone must fail.
        byte[] crcbad = enc.clone(); crcbad[18] ^= 0x01;
        throwsPayload("BIT-04", "CRC field bit flip rejected", crcbad, PayloadError.BAD_CRC);
    }

    // ------------------------------------------------------------ truncation

    static void truncationTests() {
        byte[] enc = encode(TOKEN_A, 0);
        int wrong = 0;
        int checked = 0;
        for (int len = 0; len <= 30; len++) {
            if (len == 19) continue;
            byte[] slice = Arrays.copyOf(enc, len);
            checked++;
            try {
                decode(slice);
            } catch (PayloadException e) {
                if (e.error == PayloadError.WRONG_LENGTH) wrong++;
            }
        }
        eq("TRUNC-01", "every length 0..30 except 19 rejected as WRONG_LENGTH",
                checked, wrong);
        throwsPayload("TRUNC-02", "grown payload (32 bytes) rejected", Arrays.copyOf(enc, 32), PayloadError.WRONG_LENGTH);
    }

    // ------------------------------------------------------------ D-08 debounce boundaries

    static void debounceBoundaryTests() {
        Registry r = new Registry();
        r.add(reg(TOKEN_A, "Bedroom", "rule-1", true));
        byte[] pa = encode(TOKEN_A, 0);
        TargetLookup t = targets("rule-1");

        Debounce d1 = new Debounce(2000);
        eq("DEBB-01", "t=0 first tap executes",
                Decision.EXECUTE, resolve(pa, r, t, false, d1, 0).decision);
        eq("DEBB-02", "t=1999 suppressed",
                Decision.NOOP_DEBOUNCED, resolve(pa, r, t, false, d1, 1999).decision);
        eq("DEBB-03", "t=2000 executes (window boundary is inclusive of expiry)",
                Decision.EXECUTE, resolve(pa, r, t, false, d1, 2000).decision);

        Debounce d2 = new Debounce(2000);
        resolve(pa, r, t, false, d2, 0);
        eq("DEBB-04", "t=2001 executes on a fresh window",
                Decision.EXECUTE, resolve(pa, r, t, false, d2, 2001).decision);

        // A suppressed tap must NOT extend the window (no sliding).
        Debounce d3 = new Debounce(2000);
        resolve(pa, r, t, false, d3, 0);        // execute, anchor = 0
        resolve(pa, r, t, false, d3, 1999);     // suppressed, anchor must stay 0
        eq("DEBB-05", "suppressed tap does not slide the window (t=2001 executes)",
                Decision.EXECUTE, resolve(pa, r, t, false, d3, 2001).decision);

        // Internal configurability is required until usability testing.
        Debounce d4 = new Debounce(5000);
        resolve(pa, r, t, false, d4, 0);
        eq("DEBB-06", "configurable window: 4999 suppressed at 5000ms",
                Decision.NOOP_DEBOUNCED, resolve(pa, r, t, false, d4, 4999).decision);
        eq("DEBB-07", "configurable window: 5000 executes",
                Decision.EXECUTE, resolve(pa, r, t, false, d4, 5000).decision);

        Debounce d5 = new Debounce(0);
        resolve(pa, r, t, false, d5, 0);
        eq("DEBB-08", "zero window never suppresses",
                Decision.EXECUTE, resolve(pa, r, t, false, d5, 0).decision);

        // Monotonic-clock discipline: a backwards clock must not unlock a duplicate.
        Debounce d6 = new Debounce(2000);
        resolve(pa, r, t, false, d6, 10_000);
        eq("DEBB-09", "clock moving backwards still suppresses (no wall-clock trust)",
                Decision.NOOP_DEBOUNCED, resolve(pa, r, t, false, d6, 9_000).decision);
    }

    // ------------------------------------------------------------ D-19 Unicode scalars

    static String repeat(char c, int n) {
        StringBuilder sb = new StringBuilder(); for (int i = 0; i < n; i++) sb.append(c); return sb.toString();
    }

    static void unicodeTests() {
        // scalar counting itself
        eq("U-01", "ASCII 'Bedroom' is 7 scalars", 7, scalarCount("Bedroom"));
        eq("U-02", "emoji U+1F319 is 1 scalar", 1, scalarCount("\uD83C\uDF19"));
        eq("U-03", "supplementary U+1D11E is 1 scalar", 1, scalarCount("\uD834\uDD1E"));
        eq("U-04", "combining 'e'+U+0301 is 2 scalars", 2, scalarCount("e\u0301"));
        eq("U-05", "lone high surrogate is invalid", -1, scalarCount("\uD800"));
        eq("U-06", "lone low surrogate is invalid", -1, scalarCount("\uDC00"));
        eq("U-07", "64 ASCII is 64 scalars", 64, scalarCount(repeat('a', 64)));

        // acceptance / rejection through the contract
        eq("U-08", "ASCII alias accepted", null, validate(reg(TOKEN_A, "Bedroom", "t", true)));
        eq("U-09", "emoji alias accepted", null, validate(reg(TOKEN_A, "\uD83C\uDF19 Bedroom", "t", true)));
        eq("U-10", "supplementary-plane alias accepted", null,
                validate(reg(TOKEN_A, "\uD834\uDD1E Study", "t", true)));
        eq("U-11", "combining marks accepted", null, validate(reg(TOKEN_A, "e\u0301tude", "t", true)));

        eq("U-12", "exactly 64 ASCII scalars accepted", null,
                validate(reg(TOKEN_A, repeat('a', 64), "t", true)));
        eq("U-13", "65 ASCII scalars rejected", ValidationError.ALIAS_TOO_LONG,
                validate(reg(TOKEN_A, repeat('a', 65), "t", true)));

        // 63 ASCII + 1 emoji = 64 SCALARS but 65 UTF-16 units: must be ACCEPTED.
        eq("U-14", "64 scalars that are 65 UTF-16 units accepted (proves scalar counting)",
                null, validate(reg(TOKEN_A, repeat('a', 63) + "\uD83C\uDF19", "t", true)));
        eq("U-15", "that alias really is 65 UTF-16 units", 65,
                (repeat('a', 63) + "\uD83C\uDF19").length());

        // 64 ASCII + 1 emoji = 65 scalars: must be REJECTED.
        eq("U-16", "65 scalars rejected even though graphemes differ", ValidationError.ALIAS_TOO_LONG,
                validate(reg(TOKEN_A, repeat('a', 64) + "\uD83C\uDF19", "t", true)));

        // control characters and malformed input
        eq("U-17", "embedded newline rejected", ValidationError.ALIAS_CONTROL_CHARS,
                validate(reg(TOKEN_A, "bed\nroom", "t", true)));
        eq("U-18", "embedded NUL rejected", ValidationError.ALIAS_CONTROL_CHARS,
                validate(reg(TOKEN_A, "bed\u0000room", "t", true)));
        eq("U-19", "DEL (0x7F) rejected", ValidationError.ALIAS_CONTROL_CHARS,
                validate(reg(TOKEN_A, "bed\u007Froom", "t", true)));
        eq("U-20", "whitespace-only alias is empty after trim", ValidationError.ALIAS_EMPTY,
                validate(reg(TOKEN_A, "\t \n", "t", true)));
        eq("U-21", "lone surrogate alias rejected as invalid Unicode", ValidationError.SCALAR_INVALID,
                validate(reg(TOKEN_A, "bed\uD800room", "t", true)));
        eq("U-22", "combining mark alone is a valid scalar", null,
                validate(reg(TOKEN_A, "\u0301", "t", true)));
    }

    // ------------------------------------------------------------ D-05 lossless analysis

    static void losslessTests() {
        WireValue naiveKnown = decodeWire("manual", false);
        ok("L-01", "known value is lossless under naive decode",
                naiveKnown != null && naiveKnown.isLossless());

        WireValue naiveFuture = decodeWire("gesture_2027", false);
        eq("L-02", "naive decode LOSES the original future value",
                "unknown", naiveFuture == null ? null : naiveFuture.mapped);
        ok("L-03", "naive decode of a future value is therefore lossy",
                naiveFuture != null && !naiveFuture.isLossless());

        WireValue losslessFuture = decodeWire("gesture_2027", true);
        eq("L-04", "preserving decode keeps the original future value",
                "gesture_2027", losslessFuture == null ? null : losslessFuture.mapped);
        ok("L-05", "preserving decode round-trips byte-identically",
                losslessFuture != null && losslessFuture.isLossless()
                        && "gesture_2027".equals(losslessFuture.encode()));

        eq("L-06", "malformed value never decodes (fail closed)", null, decodeWire("NFC", true));
        eq("L-07", "non-string never decodes (fail closed)", null, decodeWire(42, true));

        boolean allKnownLossless = true;
        for (String s : KNOWN_SOURCES) {
            WireValue v = decodeWire(s, false);
            if (v == null || !v.isLossless()) { allKnownLossless = false; break; }
        }
        ok("L-08", "every known source value is lossless", allKnownLossless);

        boolean futureNeverBecomesKnown = true;
        for (String s : new String[]{"gesture_2027", "nfc_v2", "a", "zzzz"}) {
            WireValue v = decodeWire(s, false);
            if (v == null || !(v.encode().equals("unknown"))) { futureNeverBecomesKnown = false; break; }
        }
        ok("L-09", "future values map only to 'unknown', never to a known value", futureNeverBecomesKnown);

        // A known value must never be rewritten by the preserving path.
        WireValue knownPreserved = decodeWire("nfc", true);
        ok("L-10", "preserving decode leaves known values untouched",
                knownPreserved != null && "nfc".equals(knownPreserved.encode()));
    }

    static void fail(String id, String why) {
        fail++; failures.add(id + " " + why);
        System.out.printf("FAIL %-6s %s%n", id, why);
    }

    static void emitFixtures() {
        System.out.println("# Flint NFC S2 payload fixture vectors (v1)");
        System.out.println("# format: token_hex crc8 payload_hex");
        for (byte[] t : new byte[][]{TOKEN_A, TOKEN_B,
                unhex("ffffffffffffffffffffffffffffffff"),
                unhex("00112233445566778899aabbccddeeff")}) {
            byte[] p = encode(t, 0);
            System.out.println(hex(t) + " " + String.format("%02x", p[18]) + " " + hex(p));
        }
    }
}
