# S2 — Android / iOS compatibility analysis

**Status:** contract-level analysis. No production code, no framework code, nothing compiled for
either platform.

---

## 1. What is actually verified vs. designed

| Claim | Class | Evidence |
| --- | --- | --- |
| 19-byte payload round trips in a reference implementation | **REAL (Java, executed)** | `test-output.txt`, 99/99 |
| Deterministic fixture vectors exist for both platforms | **REAL (Java, executed)** | `payload-vectors.txt` |
| Android NFC APIs exist at `minSdk 23` | **STATIC (SDK inspection)** | Phase 0: `android.jar` + `api-versions.xml` |
| iOS Core NFC exists at iOS 16.0 | **STATIC (documentation)** | `02-ios-nfc-research.md` |
| Kotlin implementation is correct | **NOT RUN — no compiler** | `nfc-contract/kotlin/` is a review artifact |
| Swift implementation is correct | **NOT RUN — no toolchain** | `nfc-contract/swift/` is a review artifact |
| Any tag reads/ writes | **NOT RUN — no hardware** | Phase 0 |

Nothing in this document is a hardware claim.

---

## 2. NDEF record construction (both platforms)

| Aspect | Android | iOS |
| --- | --- | --- |
| Build record | `NdefRecord.createMime("application/x-flint-nfc", payload19)` (API 16+) | `NFCNDEFPayload(format: .media, type: "application/x-flint-nfc".data(using:.utf8)!, identifier: Data(), payload: payload19)` |
| Read record | `ndefMessage.records.firstOrNull { it.toMimeType() == MIME }` | `message.records.first { $0.typeNameFormat == .media && String(data:$0.type, encoding:.utf8) == MIME }` |
| Reject others | ignore any record whose MIME differs | same |
| Max payload | NTAG215 CC → 496 B area; ours 19 B | same |

**Type encoding note:** the MIME type must be encoded as UTF-8 ASCII bytes in the record `type`
field — *not* as a URI. Getting this wrong silently produces a tag that no reader recognises.

### 2.1 Android API levels

| API | Since | minSdk 23 |
| --- | --- | --- |
| `NdefRecord.createMime` | 16 | ✅ |
| `NdefRecord.toMimeType` | 16 | ✅ |
| `NfcAdapter.enableReaderMode` | 19 | ✅ |
| `Tag.getId` | 10 | ✅ |
| `NfcAdapter.ignore` | **24** | ⚠️ guard required (not needed by S2; relevant in S3) |

### 2.2 iOS entitlement dependency

| Granted formats | UID available | NDEF read | S2 impact |
| --- | --- | --- | --- |
| `TAG` | ✅ | ✅ | none — all fields available |
| `NDEF` | ❌ | ✅ | `uidHintHex` simply stays null; **contract unaffected** |
| Both | ✅ | ✅ | none |
| Neither | ❌ | ❌ | iOS cannot ship; S2 contract still valid |

The contract was deliberately designed so that `uidHintHex` is optional. **S2 does not depend on the
entitlement**, which is why it could be completed before the Account Holder answers.

---

## 3. Cross-implementation parity requirements

These are the only places the two codebases must agree bit-for-bit:

| Requirement | Test |
| --- | --- |
| Byte layout and field order | fixture vectors |
| CRC-8/ATM parameters (poly/init/no-reflect) | fixture vectors + P-05 |
| Version gate behaviour | P-12/P-13 |
| All-zero token rejection | P-16 |
| Token canonical form (lowercase hex, 32 chars) | I-01/I-02 |
| Registry wire form | R-21…R-25 |
| Decision order | X-01…X-15 |
| Debounce window semantics | DEB-01…DEB-05 |

Everything else (storage, UI, threading) is deliberately platform-local.

---

## 4. Divergences that are expected and acceptable

| Area | Android | iOS | Why acceptable |
| --- | --- | --- | --- |
| Permission prompt | none (normal permission) | `NFCReaderUsageDescription` at first scan | platform norms |
| Capability gate | `hasSystemFeature` + adapter non-null | `NFCNDEFReaderSession.readingAvailable` | platform norms |
| Reader lifecycle | reader mode enabled/disabled in `onResume`/`onPause` | session starts on user action, invalidated on background | Core NFC has no ambient polling |
| UID availability | always via `Tag.getId()` | only with `TAG` entitlement | documented |
| Session start call | `commitTimer` → `startSessionIfIdle` | `FlintShortcutsRunner` → `startBlockNow` | engines differ |
| Clock for debounce | `elapsedRealtime` | `ContinuousClock` | both monotonic |

**Both platforms must reach identical *decisions*** for the same payload+registry+state, even though
the calls beneath differ. That is what the parity fixtures enforce.

---

## 5. Risks specific to compatibility

| ID | Risk | Mitigation |
| --- | --- | --- |
| CMP-1 | MIME type encoded as URI instead of media type on one platform → tag unreadable by the other | fixture tag written in S3, read in S5 (V-09); reject early |
| CMP-2 | CRC implemented with a different variant (reflect/xorout) → cross-platform mismatch | 4 published fixture vectors; a single mismatched table entry is caught immediately |
| CMP-3 | Hex case mismatch in registry keys | canonicalisation is normative (I-01/I-02) |
| CMP-4 | Android treats `toMimeType()` as nullable and crashes on non-MIME records | contract says ignore non-MIME records; adapter must null-check |
| CMP-5 | Swift `Data` index semantics (`Data` is 0-based, but subdata ranges differ from `Array`) | implementation note in the Swift file; verify on macOS |
| CMP-6 | Unicode alias length measured in code points vs grapheme clusters | contract specifies **code points**; both platforms use `codePointCount` / `unicodeScalars.count` — note Swift `count` is graphemes, so implementers must use `unicodeScalars` |

CMP-6 is a real trap: Kotlin `String.length` counts UTF-16 units, Swift `String.count` counts
grapheme clusters, and the contract specifies **Unicode code points**. Implementers on both sides must
use an explicit code-point count. Flagged for S3/S5 review.

---

## 6. What S2 deliberately did not do

- No Android module, no Gradle change, no manifest change.
- No iOS file in `ios-app`, no entitlement, no `project.yml` change.
- No NDEF writing on hardware.
- No claim that either platform implementation compiles or runs.
