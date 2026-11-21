package flint.nfc;

import java.nio.charset.StandardCharsets;
import java.util.*;
import java.util.regex.Pattern;

/**
 * ============================================================================
 *  FLINT NFC — S2 SHARED CONTRACT (reference implementation, Java)
 * ============================================================================
 *
 * This is a TOOLCHAIN CONFORMANCE HARNESS, not production code and not Android/iOS code.
 * It exists because the authorised scope for this stage forbids production implementation and
 * because Java is the only compiler available on this host. The Kotlin (Android) and Swift (iOS)
 * implementations must satisfy the same rules and the same fixture vectors.
 *
 * It defines, executable and testable:
 *   - the 19-byte NDEF payload codec (version + token + flags + CRC-8)
 *   - identifier validation
 *   - the registration record and its validation rules
 *   - the local registry (in-memory + wire serialisation)
 *   - the resolver decision table and ordering
 *   - debounce state
 *   - the D-05 wire-value classifier (known / unknown-future / malformed)
 *
 * SECURITY POSITION (non-negotiable): the token identifies a tag. It does NOT authenticate one.
 * The CRC detects corruption, not forgery. Nothing here may be used to authorise anything.
 */
public final class FlintNfcContract {

    private FlintNfcContract() {}

    // ---------------------------------------------------------------- constants

    public static final String MIME_TYPE = "application/x-flint-nfc";
    public static final int PAYLOAD_VERSION = 0x01;
    public static final int PAYLOAD_LENGTH = 19;
    public static final int TOKEN_BYTES = 16;
    public static final int OFFSET_TOKEN = 1;
    public static final int OFFSET_FLAGS = 17;
    public static final int OFFSET_CRC = 18;
    public static final int MAX_UID_HINT_BYTES = 7;
    /** D-19: the alias limit is defined in UNICODE SCALAR VALUES, not UTF-16 units or graphemes. */
    public static final int MAX_ALIAS_SCALARS = 64;
    public static final long DEFAULT_DEBOUNCE_MS = 2000L;

    // ---------------------------------------------------------------- errors

    public enum PayloadError {
        WRONG_LENGTH, UNSUPPORTED_VERSION, BAD_TOKEN, BAD_CRC
    }

    public static final class PayloadException extends Exception {
        public final PayloadError error;
        public PayloadException(PayloadError e, String m) { super(m); this.error = e; }
    }

    // ---------------------------------------------------------------- payload

    /** CRC-8/ATM: poly 0x07, init 0x00, no reflection, no final xor. */
    public static int crc8(byte[] data, int offset, int length) {
        int crc = 0x00;
        for (int i = offset; i < offset + length; i++) {
            crc ^= (data[i] & 0xFF);
            for (int b = 0; b < 8; b++) {
                crc = ((crc & 0x80) != 0) ? ((crc << 1) ^ 0x07) & 0xFF : (crc << 1) & 0xFF;
            }
        }
        return crc & 0xFF;
    }

    /**
     * Independent table-driven implementation of the SAME parameters (poly 0x07, init 0x00,
     * RefIn/RefOut false, XorOut 0x00). Used only to cross-check the bitwise version: two
     * different algorithms agreeing is meaningful evidence; one algorithm agreeing with itself is not.
     */
    private static final int[] CRC8_TABLE = buildCrc8Table();

    private static int[] buildCrc8Table() {
        int[] t = new int[256];
        for (int i = 0; i < 256; i++) {
            int crc = i;
            for (int b = 0; b < 8; b++) {
                crc = ((crc & 0x80) != 0) ? ((crc << 1) ^ 0x07) & 0xFF : (crc << 1) & 0xFF;
            }
            t[i] = crc;
        }
        return t;
    }

    public static int crc8Table(byte[] data, int offset, int length) {
        int crc = 0x00;
        for (int i = offset; i < offset + length; i++) {
            crc = CRC8_TABLE[(crc ^ data[i]) & 0xFF];
        }
        return crc & 0xFF;
    }

    public static final class Payload {
        public final int version;
        public final byte[] token;
        public final int flags;

        public Payload(int version, byte[] token, int flags) {
            this.version = version;
            this.token = token.clone();
            this.flags = flags;
        }
        public String tokenHex() { return hex(this.token); }
    }

    /** Encode exactly 19 bytes. Writers MUST use flags = 0. */
    public static byte[] encode(byte[] token, int flags) {
        if (token == null || token.length != TOKEN_BYTES) {
            throw new IllegalArgumentException("token must be exactly 16 bytes");
        }
        if (isAllZero(token)) {
            throw new IllegalArgumentException("token must not be all zero (uninitialised buffer)");
        }
        if (flags != 0) {
            throw new IllegalArgumentException("v1 writers must write flags = 0");
        }
        byte[] out = new byte[PAYLOAD_LENGTH];
        out[0] = (byte) PAYLOAD_VERSION;
        System.arraycopy(token, 0, out, OFFSET_TOKEN, TOKEN_BYTES);
        out[OFFSET_FLAGS] = (byte) flags;
        out[OFFSET_CRC] = (byte) crc8(out, 0, OFFSET_CRC);
        return out;
    }

    /**
     * Decode with fail-closed semantics.
     *  - wrong length            -> WRONG_LENGTH
     *  - version != 0x01         -> UNSUPPORTED_VERSION  (never reinterpreted)
     *  - all-zero token          -> BAD_TOKEN
     *  - CRC mismatch            -> BAD_CRC
     * Flags are IGNORED by v1 readers (no v1 decision depends on them); they are preserved for
     * diagnostics only.
     */
    public static Payload decode(byte[] raw) throws PayloadException {
        if (raw == null) throw new PayloadException(PayloadError.WRONG_LENGTH, "null payload");
        if (raw.length != PAYLOAD_LENGTH) {
            throw new PayloadException(PayloadError.WRONG_LENGTH, "length=" + raw.length);
        }
        int version = raw[0] & 0xFF;
        if (version != PAYLOAD_VERSION) {
            throw new PayloadException(PayloadError.UNSUPPORTED_VERSION, "version=" + version);
        }
        byte[] token = Arrays.copyOfRange(raw, OFFSET_TOKEN, OFFSET_TOKEN + TOKEN_BYTES);
        if (isAllZero(token)) {
            throw new PayloadException(PayloadError.BAD_TOKEN, "token is all zero");
        }
        int expected = crc8(raw, 0, OFFSET_CRC);
        int actual = raw[OFFSET_CRC] & 0xFF;
        if (expected != actual) {
            throw new PayloadException(PayloadError.BAD_CRC,
                    String.format("expected=%02x actual=%02x", expected, actual));
        }
        return new Payload(version, token, raw[OFFSET_FLAGS] & 0xFF);
    }

    // ---------------------------------------------------------------- identifiers

    private static final Pattern TOKEN_HEX = Pattern.compile("^[0-9a-f]{32}$");
    private static final Pattern UID_HEX = Pattern.compile("^(^$|[0-9a-f]{2,14})$");

    public static boolean isAllZero(byte[] b) {
        for (byte x : b) if (x != 0) return false;
        return true;
    }

    /**
     * D-19: count UNICODE SCALAR VALUES.
     * Returns -1 when the input is not valid Unicode text (lone surrogate), which must be rejected
     * rather than silently measured. Never use UTF-16 length or grapheme clusters for the limit.
     */
    public static int scalarCount(String s) {
        if (s == null) return -1;
        int n = 0;
        for (int i = 0; i < s.length(); ) {
            char c = s.charAt(i);
            if (Character.isHighSurrogate(c)) {
                if (i + 1 >= s.length() || !Character.isLowSurrogate(s.charAt(i + 1))) return -1;
                i += 2;
            } else if (Character.isLowSurrogate(c)) {
                return -1; // lone low surrogate
            } else {
                i += 1;
            }
            n++;
        }
        return n;
    }

    /** Canonical token form: 32 lowercase hex characters. */
    public static String canonicalTokenHex(byte[] token) {
        if (token == null || token.length != TOKEN_BYTES) return null;
        return hex(token);
    }

    /** Accepts uppercase input, returns canonical lowercase, or null if the shape is wrong. */
    public static String canonicaliseTokenHex(String input) {
        if (input == null) return null;
        String lower = input.trim().toLowerCase(Locale.ROOT);
        if (!TOKEN_HEX.matcher(lower).matches()) return null;
        if (lower.chars().allMatch(c -> c == '0')) return null;
        return lower;
    }

    public static boolean isValidUidHint(String hexUid) {
        if (hexUid == null) return true; // optional
        return UID_HEX.matcher(hexUid).matches() && (hexUid.length() % 2 == 0);
    }

    // ---------------------------------------------------------------- registration

    public enum ValidationError {
        TOKEN_INVALID, ALIAS_EMPTY, ALIAS_TOO_LONG, ALIAS_CONTROL_CHARS,
        SCALAR_INVALID, TARGET_EMPTY, UID_HINT_INVALID, SCHEMA_UNSUPPORTED
    }

    public static final class Registration {
        public static final int SCHEMA_VERSION = 1;

        public final String tokenHex;     // canonical key
        public final String alias;
        public final String targetId;     // opaque; resolved by the platform adapter
        public final boolean enabled;
        public final long createdAtMs;
        public final String uidHintHex;   // nullable, non-secret, never used for lookup
        public final int schemaVersion;

        public Registration(String tokenHex, String alias, String targetId, boolean enabled,
                            long createdAtMs, String uidHintHex, int schemaVersion) {
            this.tokenHex = tokenHex; this.alias = alias; this.targetId = targetId;
            this.enabled = enabled; this.createdAtMs = createdAtMs;
            this.uidHintHex = uidHintHex; this.schemaVersion = schemaVersion;
        }

        public Registration withEnabled(boolean e) {
            return new Registration(tokenHex, alias, targetId, e, createdAtMs, uidHintHex, schemaVersion);
        }
    }

    public static ValidationError validate(Registration r) {
        if (r == null) return ValidationError.TOKEN_INVALID;
        if (r.schemaVersion != Registration.SCHEMA_VERSION) return ValidationError.SCHEMA_UNSUPPORTED;
        if (canonicaliseTokenHex(r.tokenHex) == null) return ValidationError.TOKEN_INVALID;
        if (r.alias == null || r.alias.trim().isEmpty()) return ValidationError.ALIAS_EMPTY;
        int scalars = scalarCount(r.alias);
        if (scalars < 0) return ValidationError.SCALAR_INVALID;
        if (scalars > MAX_ALIAS_SCALARS) return ValidationError.ALIAS_TOO_LONG;
        for (int i = 0; i < r.alias.length(); i++) {
            char c = r.alias.charAt(i);
            if (c < 0x20 || c == 0x7F) return ValidationError.ALIAS_CONTROL_CHARS;
        }
        if (r.targetId == null || r.targetId.trim().isEmpty()) return ValidationError.TARGET_EMPTY;
        if (!isValidUidHint(r.uidHintHex)) return ValidationError.UID_HINT_INVALID;
        return null; // valid
    }

    // ---------------------------------------------------------------- registry

    public enum RegistryError { DUPLICATE_TOKEN, NOT_FOUND, INVALID_RECORD }

    public static final class Registry {
        private final LinkedHashMap<String, Registration> byToken = new LinkedHashMap<>();

        public RegistryError add(Registration r) {
            ValidationError e = validate(r);
            if (e != null) return RegistryError.INVALID_RECORD;
            String key = canonicaliseTokenHex(r.tokenHex);
            if (byToken.containsKey(key)) return RegistryError.DUPLICATE_TOKEN;
            byToken.put(key, r);
            return null;
        }

        public Registration get(String tokenHex) {
            String key = canonicaliseTokenHex(tokenHex);
            return key == null ? null : byToken.get(key);
        }

        public boolean remove(String tokenHex) {
            String key = canonicaliseTokenHex(tokenHex);
            return key != null && byToken.remove(key) != null;
        }

        /** Explicit reassignment: replaces the mapping, keeps the same token. */
        public RegistryError reassign(String tokenHex, Registration replacement) {
            String key = canonicaliseTokenHex(tokenHex);
            if (key == null || !byToken.containsKey(key)) return RegistryError.NOT_FOUND;
            ValidationError e = validate(replacement);
            if (e != null) return RegistryError.INVALID_RECORD;
            byToken.put(key, replacement);
            return null;
        }

        public List<Registration> all() { return new ArrayList<>(byToken.values()); }
        public int size() { return byToken.size(); }

        /** Deterministic line format; Base64-URL for free text to avoid delimiter collisions. */
        public String serialise() {
            StringBuilder sb = new StringBuilder("FLINT-NFC-REGISTRY\t1\n");
            List<Registration> sorted = new ArrayList<>(byToken.values());
            sorted.sort(Comparator.comparing(r -> r.tokenHex));
            for (Registration r : sorted) {
                sb.append(r.tokenHex).append('\t')
                  .append(b64(r.alias)).append('\t')
                  .append(b64(r.targetId)).append('\t')
                  .append(r.enabled ? '1' : '0').append('\t')
                  .append(r.createdAtMs).append('\t')
                  .append(r.uidHintHex == null ? "" : r.uidHintHex).append('\t')
                  .append(r.schemaVersion).append('\n');
            }
            return sb.toString();
        }

        public static Registry deserialise(String text) {
            Registry reg = new Registry();
            String[] lines = text.split("\n");
            if (lines.length == 0 || !lines[0].startsWith("FLINT-NFC-REGISTRY")) {
                throw new IllegalArgumentException("bad registry header");
            }
            for (int i = 1; i < lines.length; i++) {
                String line = lines[i];
                if (line.isEmpty()) continue;
                String[] f = line.split("\t", -1);
                if (f.length != 7) throw new IllegalArgumentException("bad record at line " + (i + 1));
                Registration r = new Registration(f[0], unb64(f[1]), unb64(f[2]),
                        "1".equals(f[3]), Long.parseLong(f[4]),
                        f[5].isEmpty() ? null : f[5], Integer.parseInt(f[6]));
                if (reg.add(r) != null) throw new IllegalArgumentException("invalid record at line " + (i + 1));
            }
            return reg;
        }

        private static String b64(String s) {
            return Base64.getUrlEncoder().withoutPadding().encodeToString(s.getBytes(StandardCharsets.UTF_8));
        }
        private static String unb64(String s) {
            return new String(Base64.getUrlDecoder().decode(s), StandardCharsets.UTF_8);
        }
    }

    // ---------------------------------------------------------------- resolver

    public enum Decision {
        EXECUTE, NOOP_UNKNOWN, NOOP_DISABLED, NOOP_DELETED_TARGET,
        NOOP_DEBOUNCED, NOOP_SESSION_ACTIVE, NOOP_AMBIGUOUS_TARGET, REJECT_MALFORMED
    }

    // ---------------------------------------------------------------- D-20 ambiguity guard

    /** How many app groups the registration's target id matches. */
    public enum TargetMatch { NONE, SINGLE, AMBIGUOUS }

    /**
     * D-20: a target id must match EXACTLY ONE group. Never "first match".
     * The caller supplies the group ids in the same order the platform would load them,
     * because the failure mode we are guarding against is precisely order-dependent selection.
     */
    public static TargetMatch matchTarget(java.util.List<String> groupIds, String targetId) {
        if (groupIds == null || targetId == null) return TargetMatch.NONE;
        int matches = 0;
        for (String id : groupIds) if (targetId.equals(id)) matches++;
        if (matches == 0) return TargetMatch.NONE;
        return matches == 1 ? TargetMatch.SINGLE : TargetMatch.AMBIGUOUS;
    }

    /** Registration / reassignment gate: refuse a missing or ambiguous target up front. */
    public enum RegistrationTargetError { TARGET_MISSING, TARGET_AMBIGUOUS }

    public static RegistrationTargetError checkRegistrationTarget(java.util.List<String> groupIds, String targetId) {
        switch (matchTarget(groupIds, targetId)) {
            case NONE: return RegistrationTargetError.TARGET_MISSING;
            case AMBIGUOUS: return RegistrationTargetError.TARGET_AMBIGUOUS;
            default: return null;
        }
    }

    /**
     * Resolution with the ambiguity guard. Same order as resolve(), except the target step
     * distinguishes 0 / 1 / many matches and refuses on many.
     *
     * There is deliberately NO "live selection" fallback parameter: a tag that cannot resolve
     * to exactly one group must refuse, not silently block a different set of apps.
     */
    public static Resolution resolveWithTargets(byte[] rawPayload, Registry registry,
                                                java.util.List<String> groupIds,
                                                boolean sessionActive, Debounce debounce, long nowMs) {
        Payload p;
        try {
            p = decode(rawPayload);
        } catch (PayloadException e) {
            return new Resolution(Decision.REJECT_MALFORMED, e.error.name(), null);
        }
        String key = canonicalTokenHex(p.token);
        Registration r = registry.get(key);
        if (r == null) return new Resolution(Decision.NOOP_UNKNOWN, "token not registered", null);
        if (!r.enabled) return new Resolution(Decision.NOOP_DISABLED, "registration disabled", null);

        switch (matchTarget(groupIds, r.targetId)) {
            case NONE:
                return new Resolution(Decision.NOOP_DELETED_TARGET, "target gone: " + r.targetId, null);
            case AMBIGUOUS:
                return new Resolution(Decision.NOOP_AMBIGUOUS_TARGET,
                        "target id matches multiple groups: " + r.targetId, null);
            default:
                break;
        }

        if (debounce != null && debounce.isSuppressed(key, nowMs)) {
            return new Resolution(Decision.NOOP_DEBOUNCED, "within " + debounce.windowMs + "ms", null);
        }
        if (sessionActive) return new Resolution(Decision.NOOP_SESSION_ACTIVE, "session running", null);
        if (debounce != null) debounce.record(key, nowMs);
        return new Resolution(Decision.EXECUTE, "", r.targetId);
    }

    // ---------------------------------------------------------------- D-21 id allocation

    /** Injectable generator so collision behaviour is deterministic in tests. */
    public interface IdSource { String next(); }

    /**
     * D-21: allocate a NEW group id, retrying while the candidate already exists.
     * Never mutates `existing`, never reuses a taken id, never falls back to overwriting.
     *
     * @throws IllegalStateException when the source cannot produce a free id within maxAttempts
     */
    public static String allocateGroupId(Set<String> existing, IdSource source, int maxAttempts) {
        if (existing == null) throw new IllegalArgumentException("existing set required");
        for (int attempt = 0; attempt < maxAttempts; attempt++) {
            String candidate = source.next();
            if (candidate == null) continue;
            if (!existing.contains(candidate)) return candidate;
        }
        throw new IllegalStateException("group id allocation exhausted after " + maxAttempts + " attempts");
    }

    /** Shape check only — existing ids must never be re-validated against a new rule. */
    public static boolean looksLikeLegacyIosGroupId(String id) {
        return id != null && id.matches("^[0-9a-f]{8}$");
    }

    public static final class Resolution {
        public final Decision decision;
        public final String detail;
        public final String targetId;
        public Resolution(Decision d, String detail, String targetId) {
            this.decision = d; this.detail = detail; this.targetId = targetId;
        }
        public String toString() { return decision + (detail.isEmpty() ? "" : " (" + detail + ")"); }
    }

    /** Target lookup is injected: the contract never invents rule semantics. */
    public interface TargetLookup { boolean exists(String targetId); }

    public static final class Debounce {
        private final long windowMs;
        private final Map<String, Long> lastTap = new HashMap<>();
        public Debounce(long windowMs) { this.windowMs = windowMs; }
        public boolean isSuppressed(String tokenHex, long nowMs) {
            Long last = lastTap.get(tokenHex);
            return last != null && nowMs - last < windowMs;
        }
        public void record(String tokenHex, long nowMs) { lastTap.put(tokenHex, nowMs); }
        public void clear() { lastTap.clear(); }
    }

    /**
     * Decision order (stable, tested):
     *   1 malformed payload      -> REJECT_MALFORMED   (no state change)
     *   2 unknown token          -> NOOP_UNKNOWN       (no state change)
     *   3 disabled               -> NOOP_DISABLED
     *   4 target missing         -> NOOP_DELETED_TARGET
     *   5 duplicate within window-> NOOP_DEBOUNCED     (does not extend the window)
     *   6 session active         -> NOOP_SESSION_ACTIVE
     *   7 otherwise              -> EXECUTE
     */
    public static Resolution resolve(byte[] rawPayload, Registry registry, TargetLookup targets,
                                     boolean sessionActive, Debounce debounce, long nowMs) {
        Payload p;
        try {
            p = decode(rawPayload);
        } catch (PayloadException e) {
            return new Resolution(Decision.REJECT_MALFORMED, e.error.name(), null);
        }
        String key = canonicalTokenHex(p.token);
        Registration r = registry.get(key);
        if (r == null) return new Resolution(Decision.NOOP_UNKNOWN, "token not registered", null);
        if (!r.enabled) return new Resolution(Decision.NOOP_DISABLED, "registration disabled", null);
        if (targets == null || !targets.exists(r.targetId)) {
            return new Resolution(Decision.NOOP_DELETED_TARGET, "target " + r.targetId, null);
        }
        if (debounce != null && debounce.isSuppressed(key, nowMs)) {
            return new Resolution(Decision.NOOP_DEBOUNCED, "within " + debounce.windowMs + "ms", null);
        }
        if (sessionActive) return new Resolution(Decision.NOOP_SESSION_ACTIVE, "session running", null);
        if (debounce != null) debounce.record(key, nowMs);
        return new Resolution(Decision.EXECUTE, "", r.targetId);
    }

    // ---------------------------------------------------------------- D-05 wire classifier

    /**
     * Classifies a persisted `source` wire value.
     *  - KNOWN     : matches an existing raw value
     *  - FUTURE    : syntactically valid identifier, not known to this build  -> tolerate, degrade to UNKNOWN
     *  - MALFORMED : not a string, empty, or violates the identifier grammar   -> caller MUST fail closed
     *
     * The distinction matters: a future value is well-formed data from a newer build; malformed data
     * is corruption. Requirement: never silently convert corruption into a permissive default.
     */
    public enum WireClass { KNOWN, FUTURE, MALFORMED }

    public static final Set<String> KNOWN_SOURCES = Collections.unmodifiableSet(
            new LinkedHashSet<>(Arrays.asList(
                    "manual", "preset", "shortcut", "pomodoro", "focus_filter", "legacy", "unknown",
                    "nfc")));

    private static final Pattern WIRE_ID = Pattern.compile("^[a-z][a-z0-9_]{0,31}$");

    public static WireClass classifySource(Object rawValue) {
        if (!(rawValue instanceof String)) return WireClass.MALFORMED;
        String s = (String) rawValue;
        if (s.isEmpty()) return WireClass.MALFORMED;
        if (!WIRE_ID.matcher(s).matches()) return WireClass.MALFORMED;
        return KNOWN_SOURCES.contains(s) ? WireClass.KNOWN : WireClass.FUTURE;
    }

    /**
     * D-05 lossless analysis: a decoded wire value plus what a re-encode would write.
     * `preserveUnknown = false` is the naive design: FUTURE is mapped to "unknown" and the
     * original string is lost. `preserveUnknown = true` keeps the raw value so a round trip is
     * byte-identical. MALFORMED is never decoded (null), preserving today's fail-closed behaviour.
     */
    public static final class WireValue {
        public final String raw;
        public final WireClass cls;
        public final String mapped;

        WireValue(String raw, WireClass cls, String mapped) {
            this.raw = raw; this.cls = cls; this.mapped = mapped;
        }
        public boolean isLossless() { return raw.equals(mapped); }
        public String encode() { return mapped; }
        public String toString() { return cls + ":" + raw + "->" + mapped; }
    }

    public static WireValue decodeWire(Object rawValue, boolean preserveUnknown) {
        WireClass cls = classifySource(rawValue);
        if (cls == WireClass.MALFORMED) return null;           // fail closed, never defaulted
        String raw = (String) rawValue;
        String mapped = (cls == WireClass.FUTURE && !preserveUnknown) ? "unknown" : raw;
        return new WireValue(raw, cls, mapped);
    }

    // ---------------------------------------------------------------- D-05 O2: dual-field model

    /** Typed view of a source value. UNKNOWN is the only value an unknown wire value may map to. */
    public enum SourceView {
        MANUAL, PRESET, SHORTCUT, POMODORO, FOCUS_FILTER, LEGACY, UNKNOWN, NFC
    }

    private static final Map<String, SourceView> VIEWS = new LinkedHashMap<>();
    static {
        VIEWS.put("manual", SourceView.MANUAL);
        VIEWS.put("preset", SourceView.PRESET);
        VIEWS.put("shortcut", SourceView.SHORTCUT);
        VIEWS.put("pomodoro", SourceView.POMODORO);
        VIEWS.put("focus_filter", SourceView.FOCUS_FILTER);
        VIEWS.put("legacy", SourceView.LEGACY);
        VIEWS.put("unknown", SourceView.UNKNOWN);
        VIEWS.put("nfc", SourceView.NFC);
    }

    public static String wireName(SourceView v) {
        for (Map.Entry<String, SourceView> e : VIEWS.entrySet()) if (e.getValue() == v) return e.getKey();
        throw new IllegalStateException("unmapped view " + v);
    }

    /**
     * O2 record: the typed value plus the preserved raw provenance.
     * `storeWire == false` means "raw is identical to the typed wire name; omit the optional field".
     */
    public static final class AuthoritySource {
        public final SourceView typed;
        public final String effectiveWire;
        public final boolean storeWire;

        AuthoritySource(SourceView typed, String effectiveWire, boolean storeWire) {
            this.typed = typed; this.effectiveWire = effectiveWire; this.storeWire = storeWire;
        }
        /** What goes in the existing required `source` field. */
        public String sourceField() { return wireName(typed); }
        /** What goes in the additive optional `sourceWire` field, or null to omit it. */
        public String sourceWireField() { return storeWire ? effectiveWire : null; }
        public String provenance() { return effectiveWire; }   // history/diagnostics only
    }

    /**
     * O2 decode with consistency enforcement.
     * @param source     required `source` field (may be null in corrupt records)
     * @param sourceWire optional preserved raw value
     * @throws IllegalArgumentException on malformed or INCONSISTENT data (fail closed)
     */
    public static AuthoritySource decodeAuthoritySource(String source, String sourceWire) {
        WireClass sourceCls = classifySource(source);
        if (sourceCls == WireClass.MALFORMED) {
            throw new IllegalArgumentException("malformed source");
        }
        SourceView typed = VIEWS.get(source);

        if (sourceWire == null) {
            return new AuthoritySource(typed, source, false);
        }
        WireClass wireCls = classifySource(sourceWire);
        if (wireCls == WireClass.MALFORMED) {
            throw new IllegalArgumentException("malformed sourceWire");
        }
        if (sourceWire.equals(source)) {
            return new AuthoritySource(typed, source, false);   // canonical: omit redundant field
        }
        // A disagreement is only legal when the typed value degraded to UNKNOWN and the wire
        // preserves a well-formed future value. Anything else is corruption, not a variant.
        if (typed != SourceView.UNKNOWN || wireCls != WireClass.FUTURE) {
            throw new IllegalArgumentException("inconsistent source/sourceWire");
        }
        return new AuthoritySource(typed, sourceWire, true);
    }

    // ---------------------------------------------------------------- util

    public static String hex(byte[] b) {
        StringBuilder sb = new StringBuilder(b.length * 2);
        for (byte x : b) sb.append(String.format("%02x", x));
        return sb.toString();
    }

    public static byte[] unhex(String s) {
        if (s == null || s.length() % 2 != 0) throw new IllegalArgumentException("odd hex");
        byte[] out = new byte[s.length() / 2];
        for (int i = 0; i < out.length; i++) {
            out[i] = (byte) Integer.parseInt(s.substring(i * 2, i * 2 + 2), 16);
        }
        return out;
    }
}
