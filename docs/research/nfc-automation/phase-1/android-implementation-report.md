# Android implementation report — NFC Phase 1 sprint

Scope: the work done **in this sprint** on top of the existing S1/S1.1/S3/D-07 implementation.
Earlier stages are documented in their own reports; this one records what changed, why, and what was
actually executed.

## 1. What the audit found

Reading the current tree against the brief produced three functional gaps and two defects. None were
in any earlier report, because earlier stages each verified their own slice.

| # | Finding | Severity | Why it mattered |
|---|---|---|---|
| A | **No code anywhere wrote a Flint payload to a sticker.** Registration only *read* an existing payload. | Blocking | The product flow ("user obtains a sticker, registers it, taps it") could never be completed. A blank NTAG215 has no payload, and Flint had no way to create one. |
| B | **Reader mode existed only inside the NFC screen.** `enableReaderMode` was called solely by `NfcTagsScreen`. | Blocking | A tap during normal app use did nothing. The feature only worked while the management screen was open. |
| C | **Row-level "change selection" bypassed the target gate.** The save path validated the target; the row path wrote it straight into the store. | Low | Could bind a tag to a missing/duplicate id (it would then fail closed at trigger time, but the UI reported success). |
| D | **Debounce was check-then-record across suspension points.** | Low | Two overlapping callbacks for one sticker could both pass the 2 s window before either recorded it. The engine still refused the second start, but the guard was not atomic. |
| E | **Lint found a static Activity reference** (`NfcReaderHost`) in the new code. | Medium | Real leak; caught by `StaticFieldLeak` and fixed before the final build. |

## 2. What was built

### 2.1 Tag programming (new)

`NfcProvisioning` decides; `NfcTagWriter` executes; the decision is unit-tested, the write needs
hardware.

- `NfcProvisioning.decide(records, writable, maxNdefBytes, token)` → `Program` | `RegisterExisting` | `Refuse(reason)`.
- Refuses when: no NDEF/NDEF-formatable technology, not writable, **any existing record**, a damaged
  Flint record, or capacity below the 45 bytes the record needs.
- `NfcProvisioning.freshToken()` → 16 bytes from `java.security.SecureRandom`, never all-zero.
- `NfcTagWriter.program(tag, token)` writes `NdefRecord.createMime("application/x-flint-nfc", payload)`,
  then **reads the sticker back** and compares the decoded token. A mismatch is reported as
  `UnverifiedWrite`, never as a clean success.
- **No irreversible operation exists**: no `makeReadOnly`, no `formatReadOnly`, no password/key
  write. A tag carrying anything at all is refused rather than overwritten.

### 2.2 App-wide foreground trigger (new)

- `NfcForegroundReader(owner, active, onTag)` owns reader mode for one owner: enables on resume,
  disables on pause/destroy/dispose, re-evaluates on `ACTION_ADAPTER_STATE_CHANGED`, and drops a
  late callback after pause.
- `MainActivity` hosts it with owner `"app"` whenever the tabs are visible, and the NFC screen takes
  the reader with owner `"nfc-screen"` while it is open.
- `NfcReaderArbiter` reference-counts the single per-Activity reader slot, so the hand-off works in
  **either** order (a stale disable from a disposed owner cannot kill a reader another owner holds).
- A tap runs the one shared `NfcTriggerCoordinator`; the outcome is surfaced as a toast. Foreign
  tags (no Flint MIME) are ignored silently, so everyday NFC tags do not spam the user.

### 2.3 Correctness fixes

- Row reassignment now goes through `NfcTargetResolver.checkRegistrationTarget` (missing/ambiguous
  refused with their own message).
- New registrations start with **no** selection: the user must choose explicitly.
- `NfcTriggerCoordinator` reserves the token in flight (`HashSet`) around the suspended decision, so
  overlapping taps of one sticker cannot both start; the reservation is released in `finally`.
- `NfcReaderHost` holds `System.identityHashCode(activity)`, not the Activity.

## 3. Files changed in this sprint

**Created**
- `android-app/core/core-nfc/src/main/kotlin/com/flint/peakfocus/core/nfc/NfcProvisioning.kt`
- `android-app/core/core-nfc/src/main/kotlin/com/flint/peakfocus/core/nfc/NfcReaderArbiter.kt`
- `android-app/core/core-nfc/src/test/kotlin/com/flint/peakfocus/core/nfc/NfcProvisioningTest.kt`
- `android-app/core/core-nfc/src/test/kotlin/com/flint/peakfocus/core/nfc/NfcReaderArbiterTest.kt`
- `android-app/feature/feature-nfc/src/main/kotlin/com/flint/peakfocus/feature/nfc/NfcForegroundReader.kt`
- `android-app/feature/feature-nfc/src/main/kotlin/com/flint/peakfocus/feature/nfc/NfcTagWriter.kt`

**Modified**
- `android-app/core/core-nfc/.../NfcTriggerCoordinator.kt` — in-flight reservation; function split into
  `onTagPayload` + private `evaluate`; **decision order and commitments unchanged**.
- `android-app/feature/feature-nfc/.../NfcTagsScreen.kt` — program flow, reader hand-off via the
  shared composable, explicit selection, ambiguity gate, reassignment gate.
- `android-app/app/.../MainActivity.kt` — NFC composition root hoisted; app-wide reader; NFC screen
  reuses the same coordinator.
- `android-app/core/core-nfc/src/test/.../NfcTriggerCoordinatorTest.kt` — one new concurrency test.

Nothing else was touched: `BlockRule`, `PrefsCodec`, `StrictPrefsCodec`, the session engine, the
arbiter, protection, `commitTimer`, the payload contract, the registry schema, and the simulator are
unchanged.

## 4. Verification actually executed (this host, this tree)

| Gate | Command | Result |
|---|---|---|
| Core NFC unit tests | `:core:core-nfc:test` | **117 tests, 0 failures** |
| Datastore regression | `:core:core-datastore:test` | **344 tests, 3 failures** — the 3 known baseline DataStore file-lock tests (pre-existing at `491afca`, unrelated to NFC) |
| Session-starter regression | `:feature:feature-blocklist:test` | **269 tests, 1 failure** — `AppDetailCopyTest > times show the weekday only when not today`, a JDK-CLDR difference (expects U+202F, this host's JDK 17 emits a space). Neither the test nor the implementation is modified in this branch. |
| Debug app | `:app:assembleDebug` | **BUILD SUCCESSFUL** |
| Release app | `:app:assembleRelease` | **BUILD SUCCESSFUL** (R8 minified, 3.2 MB) |
| Feature lint | `:feature:feature-nfc:lintRelease` | **1 warning**: `GradleDependency` (compileSdk 35 → 37 available). No errors. |
| Release manifest | `aapt2 dump badging` | `android.permission.NFC` present; `android.hardware.nfc` **not required**; no NFC intent filters |
| Release payload | dex string scan | `application/x-flint-nfc` **present**; `"NFC simulator (debug only)"` and `"Simulated tag"` **absent** |
| Debug-only isolation | source set | Simulator lives only in `app/src/debug`; release is R8-minified so class-name absence is not used as evidence — the unique UI strings are |

Host note: C: ran out of space mid-sprint (0 bytes free). Gradle's project cache was relocated to
`D:\flint-gradle-cache`; only temp directories were cleared. No source, build output under another
checkout, or user file was deleted.

## 5. Not verified (honest list)

- **No physical NFC device or NTAG215 was available.** The write path, the reader callback, the
  engine integration and every lifecycle case are unexecuted on hardware — see
  `android-ntag215-checklist.md`.
- **The Android emulator has no NFC** (`FEATURE_NFC=false`, no `nfc` service), so it cannot stand in
  for any of the above.
- The management screen and the program flow have **no Compose UI tests**; their composables were
  compiled but never driven.
- `:core:core-datastore` and `:feature:feature-blocklist` each retain a pre-existing/environmental
  failure, as listed above.
