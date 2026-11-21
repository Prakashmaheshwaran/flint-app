# S2 — NFC tag payload specification (v1, **not frozen**)

**Status:** `PROTOTYPE — approved for contract tests only` (per D-03).
**Not production-ready.** The layout may not be called frozen until a physical
**Android → iOS → Android** NDEF round trip succeeds (`V-09`).
**Executable reference:** `nfc-contract/java/FlintNfcContract.java` · fixtures: `nfc-contract/payload-vectors.txt`.

---

## 1. Arithmetic correction (must read)

Earlier documents (`13-architecture-decision-record.md` §D5, `12-*`, `phase-0-*`) described a
**19-byte** payload but gave a table whose fields summed to **18** (`1 + 16 + 1`). The size and the
layout disagreed.

**Resolution:** keep the approved **19 bytes** and give the final byte a defined job — a **CRC-8**
over the preceding bytes. A checksum is the right 19th byte because NTAG215 tags can be partially
written, and a torn write must be detected rather than acted on.

> **This is a layout decision requiring your approval** — see `decision-register.md` **D-16**.
> It does not change the approved size; it defines the byte that was previously unaccounted for.

---

## 2. Record

| Property | Value |
| --- | --- |
| NDEF record type | **MIME record** (TNF = `0x02`, well-known media type) |
| MIME type | `application/x-flint-nfc` |
| Payload length | **exactly 19 bytes** |
| Records per tag | **exactly one**; additional records are ignored, never interpreted |
| Encoding | raw binary (no text encoding, no JSON, no URL) |

**Never write a URI/absolute-URL record.** A URI record makes the OS hand the tag to a browser or
any registered handler outside Flint's control (`06-security-threat-model.md` T4).
A custom MIME record is inert to every other app.

---

## 3. Byte layout

| Offset | Size | Field | v1 value | Rules |
| --- | --- | --- | --- | --- |
| `0` | 1 | `version` | `0x01` | Readers **must** reject any other value; never reinterpret |
| `1` | 16 | `token` | CSPRNG 128-bit | Opaque. Big-endian storage order (byte 1 = most significant). **Not** authentication |
| `17` | 1 | `flags` | `0x00` | Writers **must** write `0x00`. v1 readers **ignore** it (forward-compatible) |
| `18` | 1 | `crc8` | computed | CRC-8/ATM over bytes `0..17` (18 bytes) |

Total: **19 bytes**. Capacity context: NTAG215 CC declares a 496-byte NDEF area → >25× headroom.

### 3.1 CRC definition (D-16 — conditionally approved, exact parameters)

| Parameter | Value |
| --- | --- |
| Algorithm | **CRC-8/ATM** |
| Polynomial | **`0x07`** |
| Initial value | **`0x00`** |
| RefIn | **false** |
| RefOut | **false** |
| XorOut | **`0x00`** |
| Check value (ASCII `123456789`) | **`0xF4`** ✅ verified (`KAT-01`) |
| Input range | bytes `[0, 18)` — `version ‖ token ‖ flags` |
| Stored at | byte `18` |

**Verified:** the check value `0xF4` for this exact parameter set was asserted in the conformance
suite (`KAT-01` PASS), and a second, independent **table-driven** implementation agrees with the
bitwise one on the check value, on every single-byte input (256 cases), and on all four published
fixtures (`KAT-02`, `KAT-06`, `KAT-07`).

**Corruption detection only.** The CRC detects **accidental** corruption — a torn write, a
partially programmed page, a bit flip in transit. It provides **no authentication, no integrity
against a deliberate attacker, and no anti-cloning protection**: anyone can recompute it, and a
cloned sticker carries a valid CRC by construction. It must never be used to decide whether a tag is
genuine.

Empirical coverage: all **152 single-bit** corruptions of a payload are rejected (`BIT-01`), all 19
full-byte corruptions are rejected (`BIT-02`), and every length from 0–30 other than 19 is rejected
as `WRONG_LENGTH` (`TRUNC-01`).

**Not frozen.** D-16 approval is conditional: the layout may not be declared production-ready until
the physical Android → iOS → Android NDEF round trip (`V-09`) succeeds.

---

## 4. Identifier constraints (the token)

| Rule | Detail |
| --- | --- |
| Length | exactly 16 bytes (128 bits) |
| Source | CSPRNG at registration time (`SecureRandom` / `SecRandomCopyBytes`) |
| All-zero rejected | An all-zero token is almost certainly an uninitialised buffer, not a real token |
| Canonical text form | **32 lowercase hex characters**, no separators (registry key, debug display) |
| Case handling | Input is normalised to lowercase; uppercase is accepted on input, never stored |
| Uniqueness | Registration refuses a token already present in the registry |
| Rotation | Removing and re-registering a tag generates a **new** token; the old one becomes inert locally |
| Secrecy | Treated as a capability token: never logged, never placed in history, never in analytics |

The token identifies *which sticker*; it does not prove *who* is holding it. Possession of a cloned
sticker reproduces the same token — accepted, documented, and mitigated by impact tiering
(Hardcore/Emergency Pass always confirm), not by cryptography.

---

## 5. Malformed-payload behaviour (fail closed)

| Condition | Result | Side effects |
| --- | --- | --- |
| `raw == null` | `REJECT_MALFORMED(wrong_length)` | none |
| length ≠ 19 | `REJECT_MALFORMED(wrong_length)` | none |
| `version` ≠ `0x01` | `REJECT_MALFORMED(unsupported_version)` | none |
| token all zero | `REJECT_MALFORMED(bad_token)` | none |
| CRC mismatch | `REJECT_MALFORMED(bad_crc)` | none |
| record is not our MIME type | ignored entirely (never parsed) | none |
| extra records present | first matching MIME record wins; extras ignored | none |
| NDEF unformatted / `Ndef` tech absent | `REJECT_MALFORMED(no_ndef)` at the platform layer | none |

**Never throws to the caller.** Every rejection is a value, not an exception (platform adapters must
still wrap framework calls in their own error handling).

No debounce state is recorded for a malformed payload, so a burst of garbage cannot silence a
legitimate tap.

---

## 6. Versioning and forward compatibility

| Rule | Rationale |
| --- | --- |
| `version` is the **only** compatibility gate | One field decides interpretation |
| Unknown `version` → reject, never "best effort" | A v2 layout must never be executed as v1 |
| `flags` bits are **ignored** by v1 readers | Lets a future version add advisory bits without bricking old installs |
| Adding a field requires `version` bump | No silent in-place extension |
| Writers always emit `version = 1`, `flags = 0` | Deterministic output; fixtures can be byte-compared |
| Old app reading a v2 tag | Rejects with `unsupported_version`; the user sees "this tag was written by a newer Flint" |
| New app reading a v1 tag | Fully supported forever |

### 6.1 Deliberate non-goals

No signature, no per-tag secret, no counter, no timestamp on the tag. Any of those would imply
authenticity the medium cannot provide, and would break the "identity, not authentication" boundary.

---

## 7. Fixture vectors (authoritative)

From `nfc-contract/payload-vectors.txt`, produced by the reference implementation and asserted by
the conformance suite.

**Known-answer test:** CRC-8/ATM over ASCII `123456789` = **`0xF4`** (`KAT-01`).

| token (hex) | crc8 | full payload (hex) |
| --- | --- | --- |
| `000102030405060708090a0b0c0d0e0f` | `ea` | `01000102030405060708090a0b0c0d0e0f00ea` |
| `101112131415161718191a1b1c1d1e1f` | `bf` | `01101112131415161718191a1b1c1d1e1f00bf` |
| `ffffffffffffffffffffffffffffffff` | `c2` | `01ffffffffffffffffffffffffffffffff00c2` |
| `00112233445566778899aabbccddeeff` | `ce` | `0100112233445566778899aabbccddeeff00ce` |

Both platform implementations must reproduce these bytes exactly. This is the primary
cross-platform contract test and the only thing that must match bit-for-bit between Kotlin and Swift.

### 7.1 Cross-implementation status (D-16 requirement: "identical in Java, Kotlin and Swift")

| Implementation | State |
| --- | --- |
| Java (bitwise) | **executed — 153/153** |
| Java (table-driven, independent) | **executed — agrees** |
| Kotlin | **NOT RUN** — no Kotlin/Android toolchain authorised or available; reference in `nfc-contract/kotlin/` |
| Swift | **NOT RUN** — no Swift toolchain/macOS; reference in `nfc-contract/swift/` |

The Kotlin and Swift files must be checked against these vectors before S3/S5. **"Identical across
three languages" is not yet proven** and is not claimed.

---

## 8. What this specification does **not** claim

- Not frozen; not production-ready.
- Not verified on physical tags — no `GET_VERSION`, no NDEF write/read has been executed.
- The CRC has not been proven against a torn write on real hardware.
- iOS background reading is foreclosed by the MIME-record choice (accepted).
