# S2 — Test report

**Status:** executable contract suite **green — 153/153**. No hardware, no Android, no iOS.
**Authorisation:** G0 + S2 only. Updated after the D-08 / D-16 / D-19 / D-05 sign-off.

---

## 1. Evidence classes used here (strict)

| Class | Meaning in this report |
| --- | --- |
| **REAL** | Executed on this host, output captured. Tests the Java reference implementation of the contract. |
| **SIM** | Modelled behaviour standing in for a platform (e.g. the D-05 classifier as a proxy for Swift decoding). |
| **NOT RUN** | Requires a toolchain or hardware not available. Explicitly *not* claimed. |

**Nothing below is a physical NFC result. No tag was read, written, or touched.**

---

## 2. Toolchain and how to reproduce

| Item | Value |
| --- | --- |
| Host | Windows |
| JDK | **OpenJDK 17.0.17** (Microsoft) |
| Compiler / runtime | `javac` / `java` (no build tool, no dependencies) |
| Location | `nfc-contract/java/` (isolated from `android-app` and from Flint's Gradle build) |

```bat
cd nfc-contract
javac -d out java\FlintNfcContract.java java\ContractTests.java
java -cp out flint.nfc.ContractTests          :: exit 0 == all passed
java -cp out flint.nfc.ContractTests --emit   :: regenerate payload-vectors.txt
```

Captured output: `nfc-contract/test-output.txt`.

---

## 3. Result

```
=== RESULT: 153 passed, 0 failed (of 153) ===
```

| Group | IDs | Count | Result |
| --- | --- | --- | --- |
| Payload codec | P-01…P-21 | 21 | **153/153 total** |
| Identifier validation | I-01…I-12 | 12 | |
| Registry + serialisation | R-01…R-26 (+ variants) | 30 | |
| Resolver + ordering | X-01…X-15 | 15 | |
| Debounce (original) | DEB-01…DEB-05 | 5 | |
| **CRC known-answer (D-16)** | KAT-01…KAT-07 | 7 | |
| **Corruption (D-16)** | BIT-01…BIT-04 | 4 | |
| **Truncation (D-16)** | TRUNC-01…TRUNC-02 | 2 | |
| **Debounce boundaries (D-08)** | DEBB-01…DEBB-09 | 9 | |
| **Unicode scalars (D-19)** | U-01…U-22 | 22 | |
| **D-05 lossless analysis** | L-01…L-10 | 10 | |
| D-05 wire classifier (SIM) | D-01…D-13 | 13 | |
| Forward compatibility | F-01…F-03 | 3 | |

---

## 4. What each group proves

### 4.1 Payload codec (21)
Byte layout, version gate, CRC, token rules, encode-side developer-error guards.
`P-12/P-13` prove a v2/v0 version is **rejected, never reinterpreted**; `P-14` proves a single
flipped bit is caught; `P-17` proves flags are ignored by v1 readers.

### 4.2 Identifiers (12)
Canonical lowercase 32-hex, uppercase normalisation, wrong length / non-hex / all-zero rejection,
UID-hint constraints (optional, ≤7 bytes, even length).

### 4.3 Registry (30)
Add/get/duplicate/reassign/remove, the full validation table, deterministic serialisation, and a
round trip deliberately including **delimiter characters** in alias and targetId.

> **Finding during authoring:** the first round-trip test used an alias containing a tab. The suite
> failed (R-21: expected 2 records, got 1) because the contract correctly rejects control characters.
> The *test* was wrong, not the contract. The suite now covers both: valid delimiters round-trip
> (R-22/R-22b) and control characters are rejected (R-24b).

### 4.4 Resolver (15)
Full decision table plus ordering guarantees: disabled/malformed/deleted reported before debounce
(X-12/13/14); an unknown tag does not consume debounce state (X-11); a different tag is not
suppressed (X-10); session-active enforced with a zero window (X-15).

### 4.5 CRC known-answer (7) — D-16
- **KAT-01: CRC-8/ATM over ASCII `123456789` = `0xF4`** — the value required by the approval.
- KAT-03: empty input gives the initial value `0x00`.
- KAT-05: single `0x01` byte gives `0x07`.
- **KAT-06: an independent table-driven implementation agrees with the bitwise one for all 256
  single-byte inputs.**
- KAT-07: both implementations agree on all four published fixtures.

### 4.6 Corruption (4) — D-16
- **BIT-01: all 152 single-bit corruptions of a 19-byte payload are rejected (0 accepted).**
- BIT-02: all 19 full-byte corruptions rejected.
- BIT-03: a corrupted version is reported as `UNSUPPORTED_VERSION`, not misinterpreted.
- BIT-04: a CRC-field bit flip is specifically `BAD_CRC`.

### 4.7 Truncation (2) — D-16
**TRUNC-01: every length 0–30 except 19 is rejected as `WRONG_LENGTH`** (30 cases); TRUNC-02 covers
an over-long payload.

### 4.8 Debounce boundaries (9) — D-08
1999 suppressed · **2000 executes** · 2001 executes · suppression does not slide the window ·
configurable 5000 ms (4999 suppressed / 5000 executes) · zero window · **a backwards clock still
suppresses**.

### 4.9 Unicode scalars (22) — D-19
ASCII, emoji, supplementary plane, combining marks, exactly 64, 65, and the decisive case
**64 scalars that are 65 UTF-16 units → accepted** (U-14/U-15). Control characters and malformed
input rejected; lone surrogates → `SCALAR_INVALID`.

### 4.10 D-05 lossless analysis (10)
Proves the naive mapping **is lossy** (`gesture_2027` → `unknown`), that a preserving decode is
byte-identical, that known values are unaffected, that malformed input still fails closed, and that a
future value never maps onto a known value.

### 4.11 Wire classifier (13) — **SIM**
`KNOWN` / `FUTURE` / `MALFORMED` for the `source` wire value. Models the Swift decoder proposal; not
a Swift test.

### 4.12 Forward compatibility (3)
v2 payload rejected rather than executed; all-`0xFF` token legal; newer registry record schema causes
**whole-load rejection**, not partial import.

---

## 5. What is **NOT** tested (explicitly)

| Item | Why | Who must run it |
| --- | --- | --- |
| Kotlin implementation compiles/behaves | no Kotlin/Android toolchain authorised in S2 | S3, with the repo's Gradle setup |
| Swift implementation compiles/behaves | no Swift toolchain / macOS on this host | S5, on macOS |
| XCTest T-1…T-16 (decode + authority state) | same | S5 |
| Any NDEF write/read on a real tag | no NFC hardware | S3/S6 (`V-06…V-12`) |
| Android reader-mode callbacks | no NFC hardware | S3 (`AR-04…AR-16`) |
| iOS foreground scan | no entitlement, no device | S4/S5 |
| Real engine start of a session | no integration in S2 | S3/S5 (`C-10`, `X-10`) |

**No physical-device claim is made anywhere in this report.**

---

## 6. Threats to validity

1. **Java reference, not the shipping languages.** Proves the contract is coherent; cannot prove
   Kotlin/Swift equivalence. Fixture vectors are the bridge — both must reproduce them byte-for-byte.
   **"Three languages agree" is not yet true** (Java only).
2. **Two Java algorithms are not two languages.** Bitwise-vs-table cross-check catches implementation
   mistakes, not language-semantics differences (e.g. Swift `String` scalars, Kotlin lone surrogates).
3. **Timing is injected** — debounce is tested logically, not against a real clock.
4. **D-05 results are a model** — malformed-throws must be observed in Swift.
5. **No concurrency testing** — resolver is specified pure; adapters must serialize (untested until S3).
6. **Registry serialisation is a reference format**, not the eventual DataStore/UserDefaults encoding.

---

## 7. Reproduce / audit

| Artifact | Path |
| --- | --- |
| Contract implementation | `nfc-contract/java/FlintNfcContract.java` |
| Conformance suite | `nfc-contract/java/ContractTests.java` |
| Captured output | `nfc-contract/test-output.txt` |
| Fixture vectors | `nfc-contract/payload-vectors.txt` |
| Kotlin reference (uncompiled) | `nfc-contract/kotlin/FlintNfcPayload.kt` |
| Swift reference (uncompiled) | `nfc-contract/swift/FlintNfcPayload.swift` |
