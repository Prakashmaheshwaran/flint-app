# Final validation status — NFC Phase 1

Consolidated at freeze. One page, six buckets, no blending.

**Overall: `IMPLEMENTATION COMPLETE — VERIFICATION INCOMPLETE`.**
Gate decision: `ACCEPTED WITH DOCUMENTED LIMITATIONS`. **Not submission-ready** and not claimed as such.

---

## 1. Environment gate (executed on this host)

| Check | Result |
|---|---|
| OS | `Microsoft Windows NT 10.0.26200.0` (AMD64) |
| `uname`, `sw_vers`, `plutil` | **ABSENT** |
| `xcodebuild`, `xcode-select` | **ABSENT** |
| `swift`, `swiftc`, `swiftpm` | **ABSENT** |
| `xcodegen`, `make` | **ABSENT** |
| `DEVELOPER_DIR` | empty |
| Java (for context) | Microsoft JDK 17.0.17+10-LTS |

**Consequence:** every Apple-specific command stops here. No Xcode compilation was attempted, and
none may be inferred from source reading or from anything Windows can run.

**QA pass status:** the dedicated iOS Build & Test QA subagent was dispatched (model:
`opencode/iceman-free`) and returned to the environment gate, which it cannot pass on this host. Its
own report file, `ios-mac-verification-report.md`, had not been written at consolidation time; this
document therefore rests on the orchestrator-executed gate above, which is the same host and the same
commands. Nothing in this report depends on the subagent's prose.

---

## 2. Executed successfully

| Item | Evidence |
|---|---|
| `:core:core-nfc:test` | **117 tests, 0 failures** |
| `:app:assembleDebug` | BUILD SUCCESSFUL |
| `:app:assembleRelease` | BUILD SUCCESSFUL — 3.2 MB, R8 minified |
| `:feature:feature-nfc:lintRelease` | 0 errors, 1 `GradleDependency` warning |
| Release manifest (`aapt2 dump badging`) | `NFC` permission present; `android.hardware.nfc` **not required**; no NFC intent filters |
| Release dex scan (final APK) | `"NFC simulator (debug only)"` absent · `"Simulated tag"` absent · `NfcSimulatorActivity` absent · `application/x-flint-nfc` present |
| Repo integrity | branch `feat/nfc-phase1-s2`, HEAD `491afca`, **0 commits ahead**; primary checkout `49 / 9 / 16` unchanged |

## 3. Source-inspected only (no execution anywhere)

| Item | Note |
|---|---|
| iOS payload codec, registry, resolver, coordinator, session starter | Read against the shared contract and the real `FlintSessionController` signature |
| iOS scan model / scan view / tags view | Reviewed for CoreNFC and SwiftUI API correctness; 9 defects found and fixed by reading alone |
| F-00 correction (`var current` in `reassign`, `setEnabled`) | Present at both sites; **fixed, awaiting compiler** |
| Android programming decision matrix beyond unit tests | `NfcProvisioning` is unit-tested; `NfcTagWriter` execution is inspection-only |
| Java/Kotlin/Swift payload parity | Byte-level agreement established by reading three implementations; only Java/Kotlin were ever executed |
| Debug-simulator source-set isolation | Confirmed by reading **and** by artefact scan |

## 4. Blocked by environment

| Item | Why |
|---|---|
| Swift contract baseline — **27 tests** | no Swift/SwiftPM |
| `make ios-gen` (XcodeGen) | XcodeGen absent |
| iOS build (`make ios-build` / `xcodebuild`) | no Xcode |
| iOS unit tests, incl. `FlintNfcPayloadTests` — **7 tests** | no Xcode/simulator |
| F-00 compiler verification | no compiler |
| `NFCReaderUsageDescription` presence in a built Info.plist | needs a build |
| iOS signing / embedded entitlements inspection | needs a Mac build |

## 5. Requires Apple Account Holder

| Item | Status |
|---|---|
| `com.apple.developer.nfc.readersession.formats` for `com.flint.peakfocus` | **Absent, unverified, unrequested** |
| Which formats are granted (`NDEF`, `TAG`, or both) | Unknown |
| Regenerated provisioning profile containing the entitlement | Not done |
| Confirmation that a device build can be signed | Not done |

`NDEF` alone suffices: the token is authoritative and the UID is a non-secret hint only.

## 6. Requires physical device

| Item | Status |
|---|---|
| Android: 44 cases in `android-ntag215-checklist.md` | **NOT RUN** |
| iOS: 7 preconditions + 27 cases in `ios-device-checklist.md` | **NOT RUN** |
| Cross-device tag exchange (Android-programmed → iOS) | **NOT RUN** |
| Interrupted write, read-only tag, foreign-record refusal | **NOT RUN** |
| Background/locked-device non-triggering | **NOT RUN** |

The Android emulator has no NFC (`FEATURE_NFC=false`, no `nfc` service); the iOS Simulator has no
radio. Neither can satisfy any row above.

## 7. Not applicable

| Item | Reason |
|---|---|
| D-07 history dual-name rendering (Android) | History is aggregate-only; no per-session row exists. Recorded NOT APPLICABLE with evidence. |
| Reader-mode intent filters / exported NFC components | The design uses foreground reader mode; no exported surface exists by design |
| UID-based authentication | Deliberately absent — UID is a non-secret hint, never identity |
| CRC as authentication | Deliberately absent — CRC detects accidental corruption only |

---

## 8. Records the task asked to be confirmed

| # | Item | Status |
|---|---|---|
| 5 | Nine acceptance reports | **All nine present** (`sprint-audit-matrix`, `android-implementation-report`, `s4-ios-implementation-report`, `cross-platform-protocol-parity`, `android-emulator-validation`, `physical-device-test-checklist`, `ios-mac-handoff`, `independent-acceptance-review`, `submission-readiness-report`) |
| 5 | Validation package | **All present** (`freeze-and-validation-package`, `android-ntag215-checklist`, `ios-device-checklist`, `environment-findings`) |
| 6 | Android-only tag programming documented | **Yes** — `ios-device-checklist.md` (scope note), `physical-device-test-checklist.md` (cross-device note), `freeze-and-validation-package.md` §5a, and the readiness report as limitation **L-01** |
| 7 | QA model used | **`opencode/iceman-free`** (several free IDs are unusable here: `opencode-go/glm-5.3-flash-free` → "not available"; `nvidia/*` → provider JWT fault; `nvidia/deepseek-ai/deepseek-v4.1-flash` → end-of-life) |
| 8 | Known baseline failures | Preserved separately in `environment-findings.md`: E-1 three `core-datastore` DataStore file-lock tests; E-2 `AppDetailCopyTest` JDK-CLDR space. Neither relates to NFC; neither file is modified here |
| 9 | D-07 cleanup | **Unchanged — deferred and unwired.** Not to be implemented during validation |

## 9. Mac handoff hash check (for when access exists)

The handoff records SHA-256 prefixes for the 7 new iOS files:

| File | Prefix |
|---|---|
| `NfcScanModel.swift` | `51C3A693E0BF` |
| `NfcScanView.swift` | `DC9F3881C1F4` |
| `NfcTagsView.swift` | `3AF19DF3C4F3` |
| `FlintNfcPayload.swift` | `CA57E843EE44` |
| `FlintNfcRegistration.swift` | `5CCA559FC544` |
| `FlintNfcSessionStarter.swift` | `0BAA9A4D5897` |
| `FlintNfcPayloadTests.swift` | `1270E7BE6D5E` |

Verify on the transferred tree with:

```sh
shasum -a 256 <file> | cut -c1-12
```

A mismatch means the Mac is not testing the frozen tree; stop and re-transfer.

## 10. What would change this verdict

Only four things, in this order: a green `swift test` (27), a green iOS build, a green
`FlintNfcPayloadTests` run (7), and physical outcomes on a real phone with a real NTAG215. Prose,
inspection and Windows cannot move this classification.

**No production edits, commits, pushes, resets, cleans, stashes or release deployment were
performed for this consolidation.**
