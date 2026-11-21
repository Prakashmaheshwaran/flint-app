# Cross-platform protocol parity — independent audit (Agent C)

Auditor: independent security/protocol review, reading the current tree only. **Source inspection
only** — it compiled and ran nothing. Read-only: no file was modified.

## 1. Wire format — no divergence found

All four payload implementations (`nfc-contract/java`, `nfc-contract/kotlin`,
`nfc-contract/swift-conformance`, `android-app/core/core-nfc`) agree on:

| Property | Value |
|---|---|
| MIME | `application/x-flint-nfc` |
| Length | exactly 19 bytes |
| `[0]` | version `0x01` |
| `[1..16]` | opaque token |
| `[17]` | flags — writers emit `0`, v1 readers ignore |
| `[18]` | CRC-8/ATM over `[0..17]` |
| CRC params | poly `0x07`, init `0`, RefIn/RefOut false, XorOut `0` |

**CRC known answer:** recomputed from each source; `"123456789"` → `0xF4` in Java, Kotlin
(reference and conformance) and Swift. The stored vector CRCs `ea / bf / c2 / ce` are consistent with
a range of bytes 0..17.

**Vectors:** the four shared vectors are asserted byte-for-byte in the Kotlin conformance suite and
in the Swift suite source. The Android app codec is the same algorithm (not separately asserted
against the vector file, but identical by construction and covered by its own 93-line test).

## 2. Rejection semantics — same verdicts, different representations

Every implementation rejects wrong length, unsupported version, all-zero token and bad CRC, and
every one **accepts** unknown flags when the CRC is valid. Only the representation differs
(exception vs sealed reason vs string vs Swift enum) — that is not a payload divergence.

One asymmetry, informational: Java/Kotlin-conformance/Swift surface the decoded flags value;
the Android app discards it. The app makes no decision from flags, so behaviour is unaffected.

## 3. Findings by severity

| Severity | Finding | Status in this sprint |
|---|---|---|
| **Medium** | **No token generation existed.** Registration only validated a supplied token; the audited code contained no CSPRNG minting path, so tag provisioning had no source of identifiers. | **Fixed.** `NfcProvisioning.freshToken` (SecureRandom, 16 bytes, never all-zero) with tests; uniqueness is retried against the registry before any write. |
| **Medium** | **Debounce is per-process and in-memory.** A valid token can be re-handled after process restart; the window does not survive death. | **Accepted and documented.** Bounded by the engine (a duplicate start is refused by `commitTimer`) and by the 2 s window. Persisting the window is not required for Phase 1 and would add a storage dependency to a hot path. |
| **Low** | **Row-level reassignment bypassed the target gate.** The management screen wrote a new `targetId` straight into the store, unlike the save path. | **Fixed.** Reassignment now goes through `NfcTargetResolver.checkRegistrationTarget` (missing and ambiguous both refused with their own message). |
| **Low** | **No record-count bound when scanning a hostile tag.** `readTag` maps every record the platform reports, then selects the first Flint MIME match. | **Accepted for Phase 1.** Decode is fail-closed and `NfcTagDescription.read` contains every failure; the platform already bounds NDEF size. |
| **Informational** | No UID-based trust anywhere. | Confirmed. UID is optional, non-secret metadata and never used for lookup or authorization. |
| **Informational** | No network dependency in the NFC path. | Confirmed. |
| **Informational** | No path found where a malformed or unregistered tag starts a session, or a failed start is reported as success. | Confirmed. |
| **Informational** | Corrupt registry cannot silently drop or rebind a registration; the resolver never falls back to another group. | Confirmed. |

No Critical or High findings.

## 4. Registry/orchestration parity — deliberately not byte-identical

The **payload** is unified. The **registry** is not, and should not be: Java/Kotlin conformance
model a v1 registry and an ambiguity-aware resolver; the Swift conformance package models a v2
record with a `targetExists` boolean and **no ambiguity branch**; the Android app and the new iOS
implementation both use the v2 record with count-based resolution (0/1/many).

The material gap the auditor flagged is that the **Swift conformance package cannot express an
ambiguous target**. That package is a contract fixture, not the app, but it means the ambiguity rule
is currently proven in Kotlin only. The iOS implementation follows the app rule (count-based), so
the two apps agree; the conformance package should be brought up to v2 when the Swift suite is
next touched on a Mac.

## 5. What remains unproven

- The Swift conformance suite (27 cases) has **never been executed** — no Swift toolchain here.
- Registry serialisation is **not** interoperable between Java/Kotlin v1 fixtures and the v2 app
  format. This is by design (registries are local per platform and never exchanged), but it should
  be stated in the parity documentation rather than assumed away.
