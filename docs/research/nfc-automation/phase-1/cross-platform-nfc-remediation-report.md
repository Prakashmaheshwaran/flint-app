# Cross-platform NFC remediation report — five HIGH findings

Scope: the five HIGH-severity defects from `cross-platform-nfc-comprehensive-audit.md`.
No redesign, no protocol change, no engine change. Nothing was committed.

**Overall verdict: `FIXES IMPLEMENTED BUT VERIFICATION INCOMPLETE`**
Reason: Android is executed and green; iOS is source-complete but cannot be compiled here (no Mac).

---

## 1. Executive summary

| ID | Defect | Status |
|---|---|---|
| A-01 | `java.util.Base64` (API 26+) in a pure-JVM module, app `minSdk = 23` | **FIXED AND TESTED** |
| A-02 | Compose state mutated from the NFC binder thread | **FIXED** (compiled, lint clean); no behavioural test possible without Robolectric |
| I-01 | `nfcSession.start(queue:)` — invalid CoreNFC API | **FIXED BUT NOT EXECUTED** (no Xcode) |
| I-02 | iOS registry reads one suite, writes another | **FIXED BUT NOT EXECUTED** (6 new tests unrun) |
| I-03 | iOS discarded all session-refusal reasons | **FIXED BUT NOT EXECUTED** (3 new tests unrun) |

Independent review (Agent F) returned **PASS on all five**, found **no new HIGH/CRITICAL defect**, and
confirmed the new tests are non-vacuous.

## 2. The five findings, as remediated

- **A-01**: on Android 6.0–7.1 every NFC registry read/write threw `NoClassDefFoundError`, because
  `java.util.Base64` needs API 26 and the codec lives in a JVM module that Android lint cannot check.
  JVM unit tests passed because the desktop JDK has the class.
- **A-02**: `NfcAdapter.ReaderCallback` delivers on a binder thread; the screen path wrote
  `scanMode`/`programToken`/`writing`/`message`/`pendingToken` directly, so a scan could be applied
  without recomposition (silently swallowed).
- **I-01**: `NFCNDEFReaderSession` has no `start(queue:)`; the iOS target could not build.
- **I-02**: `write` was `static` and hardcoded the app-group suite while reads used the instance
  suite — custom-suite registries (including all the iOS tests) read one store and wrote another.
- **I-03**: every `startBlockNow` error collapsed into "Couldn't start the session…", discarding
  actionable reasons (`resumeProtectionFirst`, `capacityUnavailable`, `replacementWaiting`, …).

## 3. Delegation and ownership

| Agent | Finding | Files (exclusive) | Constraint applied |
|---|---|---|---|
| A | A-01 | `NfcTagRegistry.kt`, new `NfcBase64Url.kt`, `NfcTagRegistryTest.kt` | No Gradle (lead owns execution) |
| B | A-02 | `NfcForegroundReader.kt` (and `NfcTagsScreen.kt` — not needed) | No Gradle |
| C | I-01 | `NfcScanModel.swift` | No compile claims |
| D | I-02 | `FlintNfcRegistration.swift`, new `FlintNfcRegistryTests.swift` | No compile claims |
| E | I-03 | `FlintNfcSessionStarter.swift`, new `FlintNfcSessionStarterTests.swift` | No compile claims |
| F | Independent review | none (read-only) | Did not implement |

No two agents touched the same file. I reserved all builds/tests so five concurrent Gradle
invocations could not corrupt the shared project cache.

## 4. Exact source changes

**Modified (6)**
- `android-app/core/core-nfc/.../NfcTagRegistry.kt` — `b64`/`unb64` use `NfcBase64Url`; `java.util.Base64` import removed.
- `android-app/core/core-nfc/src/test/.../NfcTagRegistryTest.kt` — 6 tests appended (existing untouched).
- `android-app/feature/feature-nfc/.../NfcForegroundReader.kt` — main-looper dispatch, `rememberUpdatedState`, gate re-check, `removeCallbacksAndMessages(null)` on dispose.
- `ios-app/Flint/Features/NFC/NfcScanModel.swift` — `start(queue: .main)` → `begin()`.
- `ios-app/Packages/FlintCore/.../FlintNfcRegistration.swift` — `write` is an instance method using `self.defaults`; four mutators updated.
- `ios-app/Packages/FlintCore/.../FlintNfcSessionStarter.swift` — `refusalMessage(for:)` + cancellation branch + generic fallback narrowed.

**Created (3)**
- `android-app/core/core-nfc/.../NfcBase64Url.kt` (83 lines)
- `ios-app/Tests/FlintNfcRegistryTests.swift` (124 lines, 6 tests)
- `ios-app/Tests/FlintNfcSessionStarterTests.swift` (65 lines, 3 tests)

`NfcTagsScreen.kt` was **not** modified — with the reader dispatching to main, its state writes become
main-thread by construction.

## 5. Why each fix is correct

- **A-01**: a dependency-free Base64url codec (alphabet `A–Z a–z 0–9 - _`, no padding on encode,
  optional padding accepted on decode, malformed input rejected). The on-disk document format is
  byte-identical, so existing registrations still load — proven by a test that asserts the exact
  encoded string for a representative record.
- **A-02**: the binder thread still evaluates the late-callback gate (semantics preserved), then posts
  to the main looper; the posted block re-checks the gate so a scan that races disposal is dropped;
  pending posts are cleared on dispose; `rememberUpdatedState` prevents a stale lambda. One post per
  callback — no double delivery.
- **I-01**: `begin()` is the documented start for this initializer (queue is supplied to `init`); the
  `state == .ready` guard prevents a second session.
- **I-02**: one `defaults` instance now serves reads and writes; the key and JSON schema are unchanged,
  so no migration and no data loss.
- **I-03**: an exhaustive switch over all 19 `FlintSessionError` cases (no `default`), so a future
  case fails compilation rather than silently becoming generic; `CancellationError` is caught first
  and never presented as a safety refusal; the generic string survives only for unknown errors.

## 6. Regression tests added

| Fix | Tests | What they prove |
|---|---|---|
| A-01 | +6 in `NfcTagRegistryTest` | Round-trip (empty/1/2/3/16/32 bytes), known answers (`foobar`→`Zm9vYmFy`, `FB FF`→`-_8`), padded/unpadded acceptance, malformed rejection (`a`, `ab*c`, `a=`), non-ASCII alias round-trip, exact-format compatibility |
| I-02 | 6 in `FlintNfcRegistryTests` | Same-suite add/get, reassign, enable/disable, remove (all across reopen), suite isolation, unavailable-suite signal |
| I-03 | 3 in `FlintNfcSessionStarterTests` | Specificity (not the generic string), required data embedded (running name, wait minutes, cap), pairwise distinctness |
| A-02 | **none** | No pure helper exists; a test needs Robolectric, which would be a new dependency |
| I-01 | **none** | CoreNFC session lifecycle is not unit-testable off-device |

## 7. Commands executed and results

| Command | Exit | Result |
|---|---|---|
| `:core:core-nfc:test --offline --rerun-tasks` | **0** | **123 tests, 0 failures** (117 before + 6 new); results stamped 2026-11-18 02:55 |
| `:app:assembleDebug --offline` | **0** | BUILD SUCCESSFUL |
| `:feature:feature-nfc:lintRelease --offline` | **0** | 0 errors; 1 pre-existing `GradleDependency` warning |
| `:core:core-datastore:test --offline` | 1 | 344 tests, **3 failures** — known baseline; `NfcTagStoreTest` 4/0, `NfcSessionContextStoreTest` 6/0 |
| `:feature:feature-blocklist:testDebugUnitTest --offline` | 1 | **269 tests, 1 failure** — `AppDetailCopyTest` (JDK CLDR) |
| `:app:assembleRelease --offline` | **0** | BUILD SUCCESSFUL, 3.2 MB, 2026-11-18 03:07 |

**Environment note:** `testDebugUnitTest` initially failed with `java.io.EOFException` while 148 tasks
were up-to-date — a corrupted cached binary result from the earlier disk-full event, not a test
failure. Removing only that task's `test-results`/`reports`/`tmp` outputs restored a real run. No
cache or unrelated output was deleted.

Release artefact re-checked after the fixes: `NfcSimulatorActivity` absent from manifest **and** dex,
`application/x-flint-nfc` present, `android.permission.NFC` present.

## 8. Before / after

| Finding | Before | After |
|---|---|---|
| A-01 | Registry encode/decode calls `java.util.Base64` → crash on API 23–25 | Pure-Kotlin codec, no API-26 class, identical bytes |
| A-02 | Tag callback writes Compose state on a binder thread | Callback posts to main; disposal race dropped |
| I-01 | `start(queue:)` — no such API | `begin()` |
| I-02 | Reads suite A, writes app-group suite | One instance suite for both |
| I-03 | One generic refusal for everything | 19 specific messages; cancellation distinct |

## 9. Independent review (Agent F)

Per-finding: **A-01 PASS · A-02 PASS · I-01 PASS · I-02 PASS · I-03 PASS**. No new HIGH or CRITICAL
defect found. F independently re-derived the Base64 maths, confirmed the produced format is unchanged,
confirmed no production `java.util.Base64` remains, confirmed the `refusalMessage` switch matches the
enum exactly (19 cases, no `default`), and judged the new tests non-vacuous (each would fail against
the pre-fix code).

F's overall verdict was `FIXES IMPLEMENTED BUT VERIFICATION INCOMPLETE`, explicitly because it could
not execute the iOS side.

## 10. Remaining risks

| Risk | Severity | Note |
|---|---|---|
| Three iOS fixes are uncompiled | **HIGH** | Cannot be closed without a Mac. Source-verified only. |
| `A-02` has no behavioural test | MEDIUM | Verified by compilation, lint and inspection; needs a device/emulator run |
| `NfcReaderLifecycle.state` is read on binder and written on main without synchronisation | LOW (pre-existing) | Flagged by F; not introduced here, out of scope, worth a follow-up |
| iOS test 5 asserts `UserDefaults(suiteName: "")` returns nil | LOW | Platform behaviour I cannot check here; if the Mac disagrees, only that assertion needs changing |
| iOS provenance still `source: .manual` (audit I-04) | MEDIUM | Deliberately out of scope for this remediation |

## 11. Android build readiness

**Ready.** Debug and release both build; 123 NFC tests pass; lint clean apart from one pre-existing
warning; the release APK contains the payload MIME and no debug simulator.

## 12. iOS source readiness

**Ready for a Mac build attempt.** All five iOS defects addressed. Six files touch no shared API
beyond `FlintCore` internals; the new tests are picked up automatically (`FlintTests` globs
`Tests/`), and `FlintTests` already depends on the `FlintCore` package.

## 13. iOS build/signing blockers

1. No macOS/Xcode here → cannot compile (blocker).
2. No `com.apple.developer.nfc.readersession.formats` entitlement (blocker for scanning).
3. No provisioning profile containing it; `Signing.local.xcconfig` absent (blocker for install).

## 14. Physical-device testing status

**NOT RUN on either platform.** The OnePlus CPH2467 in hand exposes no NFC hardware; the iPhone 12
needs a Mac build plus the entitlement. No physical result is claimed.

## 15. Git / worktree integrity

| Item | Value |
|---|---|
| Branch / HEAD | `feat/nfc-phase1-s2` / `491afca`, **0 commits ahead** |
| Changes made | 6 modified + 3 created source files (+ this report) |
| Pre-existing work | preserved untouched (203 dirty entries before this task) |
| Primary checkout | `flint-app` unchanged (`49/9/16`) |
| Actions | no commit, push, merge, reset, clean, stash, rebase, branch switch |

---

## Acceptance criteria

| Finding | Status |
|---|---|
| A-01 | **FIXED AND TESTED** |
| A-02 | **FIXED BUT NOT EXECUTED** (compiled + lint; no behavioural test) |
| I-01 | **FIXED BUT NOT EXECUTED** |
| I-02 | **FIXED BUT NOT EXECUTED** |
| I-03 | **FIXED BUT NOT EXECUTED** |

**Final verdict: `FIXES IMPLEMENTED BUT VERIFICATION INCOMPLETE`** — Android executed and green;
iOS correct by inspection and awaiting a Mac.
