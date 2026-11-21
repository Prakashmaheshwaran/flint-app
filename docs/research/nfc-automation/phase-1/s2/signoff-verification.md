# S2 sign-off verification — evidence per approved decision

**Date:** 2026-11-14 · **Scope:** G0 + S2 only. No production code changed.

Every claim below is tied to an executed test ID or a source citation. Where something could not be
verified, it says so.

---

## D-08 — Debounce 2000 ms, provisionally approved

| Requirement | Status | Evidence |
| --- | --- | --- |
| 2,000 ms per-token window | ✅ | `DEFAULT_DEBOUNCE_MS = 2000`; DEBB-01…09 |
| Monotonic clock | ✅ design + test | clock is injected; DEBB-09 shows a **backwards** clock still suppresses |
| State in memory | ✅ | `Debounce` holds a `HashMap`; no persistence API exists |
| Prevent duplicate execution on rapid taps | ✅ | DEBB-02, DEBB-05; also X-06/S-06 semantics |
| Do not persist timestamps across restarts | ✅ | no persistence code, by construction |
| A later legitimate tap executes again | ✅ | DEBB-03, DEBB-04, DEBB-05 |
| Boundary tests at 1999 / 2000 / 2001 | ✅ | DEBB-02 / DEBB-03 / DEBB-04 |
| Window internally configurable | ✅ | constructor parameter; DEBB-06/07 (5000 ms), DEBB-08 (0 ms) |

**Result: 9/9 boundary tests PASS.** No persistence, no wall clock.

---

## D-16 — CRC-8/ATM, conditionally approved

| Required parameter | Implemented | Verified |
| --- | --- | --- |
| Polynomial `0x07` | ✅ | `crc8()`; KAT-01…07 |
| Initial value `0x00` | ✅ | KAT-03 (empty input → 0x00) |
| RefIn `false` | ✅ | bitwise MSB-first, no reflection |
| RefOut `false` | ✅ | same |
| XorOut `0x00` | ✅ | no final XOR |
| **Check value `0xF4` for ASCII `123456789`** | ✅ | **KAT-01 PASS** |
| CRC covers bytes 0–17, stored in byte 18 | ✅ | P-05, P-14 |
| Known-answer tests | ✅ | KAT-01…KAT-07 |
| Single-bit corruption tests | ✅ | **BIT-01: all 152 bit positions rejected** |
| Truncated / malformed payload tests | ✅ | **TRUNC-01: every length 0–30 except 19 rejected**; TRUNC-02; BIT-02 |
| Identical in Java, Kotlin, Swift | ❌ **NOT PROVEN** | Java executed; Java table-vs-bitwise agree; **Kotlin and Swift NOT RUN** |
| Documented as corruption-only, no auth / no anti-cloning | ✅ | `payload-specification.md` §3.1 (explicit paragraph) |
| Not frozen until physical round trip | ✅ | status line + §3.1 + `decision-register.md` |

**On the "identical in three languages" requirement:** I cannot satisfy it here — there is no Kotlin
compiler and no Swift toolchain on this host. What I *can* offer is stronger than a single
implementation agreeing with itself: **two independent Java algorithms** (bitwise and table-driven)
agree on the check value, on all 256 single-byte inputs, and on all four fixture vectors
(KAT-02/06/07). The Kotlin and Swift files must be run against `payload-vectors.txt` before S3/S5.
I am not claiming cross-language equality.

---

## D-19 — Alias limit in Unicode scalar values

| Requirement | Status | Evidence |
| --- | --- | --- |
| 1–64 **scalar values** | ✅ | `MAX_ALIAS_SCALARS = 64`; `scalarCount()` |
| Not UTF-16 length | ✅ | U-14/U-15: a 64-scalar alias that is **65 UTF-16 units** is accepted |
| Not grapheme count | ✅ | U-04/U-11: combining sequence counted as 2 scalars, 1 grapheme |
| ASCII fixtures | ✅ | U-01, U-08, U-12, U-13 |
| Emoji fixtures | ✅ | U-02, U-09, U-14, U-16 |
| Supplementary-plane fixtures | ✅ | U-03, U-10 |
| Combining marks | ✅ | U-04, U-11, U-22 |
| Exactly 64 / 65 | ✅ | U-12 / U-13, U-14 / U-16 |
| Control characters + malformed | ✅ | U-17…U-21, U-05, U-06 |
| Java / Kotlin / Swift agree | ❌ **NOT PROVEN** | Java 22/22; Kotlin and Swift **NOT RUN** |

Fixtures are published in `unicode-alias-fixtures.md` with scalar / UTF-16 / grapheme counts so the
other implementations can be checked without re-deriving the cases.

**Implementation hazard documented:** Swift `String` cannot hold an unpaired surrogate, so
`SCALAR_INVALID` is unreachable from a native Swift string; Kotlin `codePointCount` counts lone
surrogates as code points and is therefore insufficient. Both need the explicit scalar walk.

---

## D-05 — Decoder direction approved, implementation not

| Requirement | Status | Evidence |
| --- | --- | --- |
| 1. Decode known values normally | ✅ model | D-01…D-04, L-01, L-08 |
| 2. Handle well-formed future values safely | ✅ model | D-05, L-02…L-05 |
| 3. Does naive mapping lose the original? | ✅ **YES** | L-02/L-03 |
| 4. Evaluate lossless representation | ✅ | `d05-lossless-decoding-analysis.md` §4, four options, O2 recommended (**D-18**) |
| 5. Malformed stays fail-closed | ✅ model | D-06…D-12, L-06, L-07 |
| 6. Prove no unknown source grants authorization | ✅ structural | §5 audit: 13 references, none in arbiter/policy/break-authorization; no switch; no `allCases` |
| 7. Old/new compatibility + round trips + protection-state preservation | ⚠️ partial | model-covered; **XCTest T-1…T-16 NOT RUN** |

**Correction issued (Finding B):** the earlier "protects against downgrade" framing overstates the
benefit. A shipped strict build cannot be changed, and **no Flint build with NFC has ever shipped**,
so the downgrade exposure for adding `case nfc` is effectively zero today. The decoder's value is
**forward** protection for future values — still worth doing, but for the correct reason.

**Production authority serialization remains unmodified, as instructed.**

---

## D-13 — Apple entitlement: three distinct states (corrected)

| State | Current value |
| --- | --- |
| Entitlement **investigation authorized** | ✅ **YES** — this stage |
| Entitlement **request submitted to Apple** | ❌ **NO** — no request exists; no Account Holder evidence recorded |
| Apple **approval received** | ❌ **NO** — nothing has been confirmed by Apple |

**The entitlement is NOT approved.** It is not "pending" either — no request has been filed. The
checklist in `phase-1/apple-entitlement-checklist.md` is preparation only; steps 8–9 there are marked
🔒 and are **not** authorised in this stage.

What would change each state:
- *Submitted* — only the Account Holder can file it; requires portal access on macOS.
- *Approved* — only Apple can confirm; record the portal capability state **and** the exact
  `readersession.formats` array actually granted.

No signing, entitlement, provisioning, or `project.yml` change was made.

---

## Cross-cutting status

| Item | State |
| --- | --- |
| Executed tests | **153 / 153 PASS** (Java reference) |
| Kotlin implementation | **NOT RUN** |
| Swift implementation | **NOT RUN** |
| Physical NDEF round trip | **NOT RUN** |
| Payload frozen | **NO** (D-03/D-16 condition) |
| Production code touched | **NO** |
| Original working tree | **untouched** (see `git-integrity.md`) |

---

## Approval still required before S3/S5

| ID | Question |
| --- | --- |
| **D-05** | Accept the decoder direction **and** choose O1 (lossy) vs **O2** (lossless, recommended) |
| **D-15** | What does `targetId` reference? |
| **D-17** | Storage key names |
| **D-18** | Same as D-05's O2 choice — recorded separately so it is not lost |
| D-14 | Who owns privacy / Data Safety updates? |

S2 is complete as a **contract**. It is not complete as a **decision set**.
