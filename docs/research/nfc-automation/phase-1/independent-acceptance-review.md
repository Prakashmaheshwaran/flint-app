# Independent acceptance review — final gate

Reviewer: Agent E (independent; did not write the feature). Basis: read-only inspection of the
current tree plus searches. It ran **no** builds and **no** tests — those are the orchestrator's
results and are labelled separately below.

**Decision: `ACCEPTED WITH DOCUMENTED LIMITATIONS`.**
Not submission-ready: iOS has never been compiled and no physical NFC validation exists.

---

## 1. The one BLOCKER the gate found — fixed during the gate

| | |
|---|---|
| **Finding** | `FlintNfcRegistry.reassign` and `setEnabled` bound the loaded records to `let current` and then wrote through it (`current[index] = …`, `current[index].enabled = …`). Swift arrays are value types, so this cannot compile. |
| **Location** | `ios-app/Packages/FlintCore/Sources/FlintCore/FlintNfcRegistration.swift` (reassign / setEnabled) |
| **Reproduction** | Any macOS build of FlintCore. |
| **Impact** | iOS target would not build at all; every iOS NFC flow is unreachable. |
| **Evidence** | Source read by the reviewer; independently confirmed by the orchestrator. |
| **Correction** | Both bindings changed to `var current`, with a comment stating why. |
| **Blocks submission** | It did; **now fixed**. Because there is no Swift compiler on this host the fix is *inspection-verified only*. |

A second, smaller correction came out of the reviewer's MEDIUM finding (F-01 below): `Programmed`
was returned even when no read-back was possible. The writer now returns `Programmed` **only** for a
positive read-back, and `UnverifiedWrite` otherwise, with UI copy that says the sticker was written
but not confirmed.

## 2. Findings register

| ID | Severity | Where | Scenario / impact | Status |
|---|---|---|---|---|
| F-00 | **BLOCKER** | `FlintNfcRegistration.swift` (reassign/setEnabled) | `let` array mutated — iOS cannot compile | **FIXED** during the gate (inspection-verified) |
| F-01 | MEDIUM | `NfcTagWriter.kt` (`formatBlank`) | A tag discovered as `NdefFormatable` cannot be read back on the same `Tag` object, so a successful `format()` was reported as `Programmed` without confirmation | **FIXED**: only a positive read-back yields `Programmed`; otherwise `UnverifiedWrite` with "written, but it couldn't be confirmed". Physical behaviour still unverified. |
| F-02 | LOW | `MainActivity.kt:324`, `NfcTagsScreen.kt:189-193` | With the NFC management screen open but idle, neither reader owner is active, so a tap does nothing there | **ACCEPTED, DOCUMENTED.** Mutual exclusion is what prevents a stale reader callback after a screen-owned scan. Passive reads on the management screen would need a second, exclusive read mode; not worth the risk in this stage. |
| F-03 | INFORMATIONAL | `FlintNfcRegistration.swift` (add/reassign/setEnabled) | Methods both throw and return an optional error; callers use `try/catch`. Misleading shape | **ACCEPTED.** No call site relies on the return. Normalising it is a refactor, explicitly out of scope for the gate. |
| F-04 | INFORMATIONAL | `NfcScanModel.swift` | iOS reader lifecycle is source-correct but never executed | **ACCEPTED.** Tracked as the iOS build/test blocker. |
| F-05 | INFORMATIONAL | `app/src/debug` + manifests | Simulator isolation | **VERIFIED by artefact scan** (section 4), which the reviewer could not do. |

No other Critical, High or Medium findings. The reviewer explicitly found **no** path where a tap
starts the wrong routine, where a failed start is reported as success, where a UID is trusted, where
a URL is opened, or where the NFC path touches the network.

## 3. The seventeen areas — reviewer verdicts (source inspection)

| # | Area | Verdict |
|---|---|---|
| 1 | Tag writing + read-back | Implemented; decision and write share one live connection; read-back on the formatted path. Blank path now honest (F-01 fix). |
| 2 | MIME and payload contract | Matches: 19 bytes, `application/x-flint-nfc`, v1, flags 0/ignored, CRC-8/ATM over 0..17. |
| 3 | Blank NTAG215 registration | Reachable end-to-end: mint → tap → write → token → `registry.add`. |
| 4 | Preservation of existing records | No overwrite path. Existing Flint → register; occupied/read-only/corrupt → refuse. No lock operation exists. |
| 5 | Interrupted/failed write | IO → refusal copy; reader held during the write; no partial write reported as clean success. |
| 6 | Normal-use detection | App-wide reader composed in `Stage.Tabs`, inactive only on the NFC detail route. |
| 7 | Android lifecycle | Resume/pause/destroy/dispose, adapter toggles, Activity-identity reset, late-callback gate. |
| 8 | iOS reader lifecycle | Single session, type-level `readingAvailable`, MIME as Data→String, cancel/timeout never success, result cleared on new scan. |
| 9 | Token resolution / duplicates | Count-based, never first-match; in-flight reservation; duplicate refused at store and before programming. |
| 10 | Reassignment + target validation | Android row/form and iOS registration/detail all gate on `checkRegistrationTarget`. |
| 11 | Deleted/missing/disabled/corrupt | Each has a typed, fail-closed outcome; corrupt store is never overwritten. |
| 12 | Session arbiter / protection | Android uses `commitTimer` with fresh safety + prerequisite gate; iOS uses `startBlockNow`; neither reads the current selection. |
| 13 | Failure/cancellation/storage | Cancellation rethrown; exceptions → refusal; cosmetic context store is write-after-commit and tolerant. |
| 14 | Release isolation | Source-set isolation confirmed by reading; **plus** the orchestrator's dex scan of the final APK. |
| 15 | iOS entitlement/signing | `Flint.entitlements` still has **no** NFC key; usage description declared in `project.yml`. |
| 16 | Payload parity | Same CRC parameters, same rejections, flags ignored on read — across Java, Kotlin (app + conformance) and Swift. **Vectors not re-executed for Swift.** |
| 17 | Privacy / local-first | No network, account, analytics, URL opening or UID identity in the NFC path. |

### The three discovered gaps — verified at execution paths, not UI

- **Tag writing** was previously absent. Now: button → token minted → reader → `NfcTagWriter.program`
  → decision → write → read-back → `registry.add`. Not just a form.
- **Normal-use reader** was previously absent. Now: `NfcForegroundReader(owner="app")` composed at
  the tabs root, routed into the same coordinator the management screen uses.
- **Reassignment** previously bypassed the gate. Now both platforms call `checkRegistrationTarget`
  before writing, and the coordinator re-applies the rule at trigger time.

## 4. What the orchestrator executed (not the reviewer)

| Gate | Result |
|---|---|
| `:core:core-nfc:test` | **117 tests, 0 failures** |
| `:app:assembleDebug` | PASSED |
| `:app:assembleRelease` | PASSED (R8, 3.2 MB, rebuilt 05:02) |
| `:feature:feature-nfc:lintRelease` | 0 errors; 1 `GradleDependency` warning |
| Release dex scan (final APK) | `"NFC simulator (debug only)"` absent, `"Simulated tag"` absent, `NfcSimulatorActivity` absent, `application/x-flint-nfc` present, new "couldn't be confirmed" copy present |
| Release manifest (`aapt2`) | NFC permission present, `android.hardware.nfc` not required, no NFC intent filters |
| `:core:core-datastore:test` | 344 tests, 3 failures — known baseline (file locks) |
| `:feature:feature-blocklist:test` | 269 tests, 1 failure — known environment (JDK CLDR space) |

## 5. What no one on this host can verify

- **iOS compilation and tests.** No macOS, Xcode or Swift. Seven compile-level defects were already
  found by reading alone, including the blocker above; assume more may surface.
- **Every physical NFC behaviour.** No NFC phone, no NTAG215, no emulator NFC. This includes the
  writer, the reader, the session bridge under a real protection state, and all lifecycle cases.
- **Apple entitlement approval.** No evidence exists; none is claimed.

## 6. Decision

**`ACCEPTED WITH DOCUMENTED LIMITATIONS`**

The Android feature is structurally sound and passes every gate this host can run. The iOS feature
is source-complete and survived a second independent pass, with its one compile blocker fixed. What
remains is not design work: it is a Mac and a phone.
