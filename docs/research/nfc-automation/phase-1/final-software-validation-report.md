# Final software validation report — NFC Phase 1

Hardware-free verification. Every claim carries one of:
**EXECUTED AND PASSED** · **EXECUTED AND FAILED** · **SOURCE INSPECTED** · **SIMULATED** ·
**BLOCKED BY ENVIRONMENT** · **NOT TESTED**.

---

## 1. Executive verdict

# `SOFTWARE VALIDATION MOSTLY COMPLETE — MINOR GAPS`

Android is executed and green end to end. iOS is source-complete and consistent but has never been
compiled. Three gaps remain, none of them a known defect:

1. iOS cannot be compiled or tested here (**BLOCKED BY ENVIRONMENT**).
2. `A-02` (main-thread dispatch) has no behavioural test — it is verified by compile + inspection only.
3. The debug simulator cannot exercise three paths: deleted-target *trigger*, cancellation/timeout,
   and hardware-unavailable.

**Freeze recommendation: yes.** No known source defect remains. The only expected future edits are
compile corrections that the first Xcode build reveals — which the freeze policy already permits.

## 2. Git / worktree integrity

| Item | Value | Class |
|---|---|---|
| Worktree | `…\flint-nfc-phase1` (dedicated) | EXECUTED AND PASSED |
| Branch / HEAD | `feat/nfc-phase1-s2` / `491afca`, **0 commits ahead** | EXECUTED AND PASSED |
| Dirty entries (`-uall`) | 207 — pre-existing feature work + remediation files | EXECUTED AND PASSED |
| iOS entries | 11 (7 feature files, 2 modified config, 2 new test files) | EXECUTED AND PASSED |
| Android entries | 45 (44 pre-existing + `NfcBase64Url.kt`) | EXECUTED AND PASSED |
| Primary checkout | `flint-app` `49 / 9 / 16` — untouched | EXECUTED AND PASSED |

No branch switch, reset, clean, stash, rebase, commit, push or merge.

## 3. Android fresh test results (forced, not `UP-TO-DATE`)

| # | Command | Exit | Result | Timestamp | Class |
|---|---|---|---|---|---|
| 1 | `:core:core-nfc:test --offline --rerun-tasks` | **0** | **123 tests, 0 failures, 0 errors** | 03:17 | EXECUTED AND PASSED |
| 2 | `:core:core-datastore:testDebugUnitTest --offline --rerun-tasks` | 1 | **344 tests, 3 failures** (known baseline) | 03:18 | EXECUTED AND FAILED (known) |
| 3 | `:feature:feature-blocklist:testDebugUnitTest --offline --rerun-tasks` | 1 | **269 tests, 1 failure** (JDK CLDR) | 03:19 | EXECUTED AND FAILED (known) |
| 4 | `:feature:feature-nfc:test --offline` | 0 | **NO-SOURCE** — the module has no tests | — | EXECUTED AND PASSED |

Known failures, unchanged in name and count from before remediation:

- `AccessStateStoreTest > actualDataStoreReopenRestoresCommittedGrantAndItsCounterTogether`
- `OpenCreditStoreTest > PC-70 real Preferences DataStore reopen…`
- `TimeLimitBootstrapMigrationTest > PC_70_PC_71_malformedLegacyValues…`
- `AppDetailCopyTest > times show the weekday only when not today` (expects U+202F; JDK 17 emits a space)

NFC storage suites inside the same module pass: `NfcTagStoreTest` 4/0, `NfcSessionContextStoreTest` 6/0
(EXECUTED AND PASSED).

## 4. Android build and lint

| Item | Result | Class |
|---|---|---|
| `:app:assembleDebug` | BUILD SUCCESSFUL; APK 19.1 MB (02:56, after the last source change) | EXECUTED AND PASSED |
| `:app:assembleRelease` | BUILD SUCCESSFUL; 3.2 MB (03:07) | EXECUTED AND PASSED |
| `:feature:feature-nfc:lintRelease` | 0 errors; 1 `GradleDependency` (compileSdk 35 → 37), pre-existing | EXECUTED AND PASSED |
| Release manifest | `android.permission.NFC` present; `android.hardware.nfc` **not required**; no NFC intent filters | EXECUTED AND PASSED |
| Release dex | `NfcSimulatorActivity` absent; `"NFC simulator (debug only)"` absent; `application/x-flint-nfc` present | EXECUTED AND PASSED |

## 5. The five remediation fixes, re-verified

| ID | Check | Result | Class |
|---|---|---|---|
| A-01 | No production `java.util.Base64`; codec round-trips; known answers (`foobar`→`Zm9vYmFy`, `FB FF`→`-_8`); exact document format asserted | 123/0 including 6 new tests | EXECUTED AND PASSED |
| A-02 | Callback posts to main looper, gate re-checked, pending posts cleared on dispose, `rememberUpdatedState` | Compiles; lint clean; **no behavioural test** | SOURCE INSPECTED |
| I-01 | `nfcSession.begin()` at line 82; no `start(queue:)` anywhere | Source verified | SOURCE INSPECTED |
| I-02 | `write` instance-bound to `self.defaults`; 4 mutators updated; 6 new tests written | Source verified; tests unrun | SOURCE INSPECTED |
| I-03 | Exhaustive 19-case `refusalMessage`; cancellation caught first; generic fallback narrowed to non-`FlintSessionError` | Source verified; 3 tests unrun | SOURCE INSPECTED |

Independent reviewer (Agent F) previously returned **PASS on all five** and found no new HIGH/CRITICAL.

## 6. Debug simulator realism

**Verdict: genuinely exercises the production pipeline.** (SIMULATED evidence, not physical.)

| Property | Evidence | Class |
|---|---|---|
| Production registry | `FlintPreferences.nfcTags(context)` — the same `nfc_tags_v1` store | SOURCE INSPECTED |
| Production coordinator | `NfcTriggerCoordinator` | SOURCE INSPECTED |
| Production session bridge | `NfcSessionStarter.create(context)` → `commitTimer` | SOURCE INSPECTED |
| No duplicated business logic | No parsing/resolution/start code in the simulator; it only builds payloads and reads outcomes | SOURCE INSPECTED |
| Cannot bypass validation | Payloads go through `NfcPayload.encode` → coordinator decode; malformed/CRC/version cases are real refusals | SOURCE INSPECTED |
| Cannot mutate rules directly | It seeds groups/tags through the production stores, then triggers the coordinator | SOURCE INSPECTED |
| Debug-only | Lives in `app/src/debug`; absent from release manifest **and** dex | EXECUTED AND PASSED |
| Real behaviour observed | On the emulator: `Started "Sim registered"`, and each refusal message was correct | **SIMULATED** |

**Coverage of the simulator (buttons):** valid, repeat/debounce, unknown, disabled, empty selection,
domain-only, bad CRC, version 2, zero token, wrong length, clear registry, seed fixtures.

**Gaps I am documenting rather than filling with a new simulator:**

| Gap | Why it matters |
|---|---|
| **Deleted-target trigger does not exist** — the fixture is seeded (`"Sim deleted"` → `no-such-group`) but no button triggers its token | The deleted-group *trigger* path can only be exercised by the coordinator unit tests, not from the UI |
| No cancellation/timeout scenario | Not reachable without a real reader session |
| No hardware-unavailable scenario | The emulator has no NFC service; the screen shows the honest unavailable state instead |
| No real NDEF delivery, tag removal, RF timing | Physically impossible to simulate |

## 7. Android coverage gaps (testable behaviour without coverage)

| Behaviour | Status |
|---|---|
| Binder→main dispatch, no lost scan | **NOT TESTED** (would need Robolectric — new dependency, declined) |
| Reader lifecycle transitions | COVERED at the state-machine level (`NfcReaderLifecycleTest` 18 tests, `NfcReaderArbiterTest` 11) |
| Duplicate scans / concurrent taps | COVERED (`NfcTriggerCoordinatorTest`, 19 tests incl. a parked-tap race) |
| Registration persistence, reassignment, enable/disable, remove | COVERED (`NfcTagStoreTest` 4, `NfcTagRegistryTest` 15) |
| Missing/deleted/ambiguous group | COVERED (resolver + coordinator) |
| Session-start rejection, cancellation | COVERED (fake port, cancellation identity) |
| **Timeout** | **NOT TESTED** (no timeout logic exists on Android — the reader session has no timeout by design) |
| Hardware unavailable | COVERED at capability level; **NOT TESTED** end-to-end at scan time |
| `NfcSessionStarter` itself | **NOT UNIT-TESTED** (prerequisite gate + `commitTimer` mapping); exercised only via the emulator |

## 8. iOS source inspection

| Item | Finding | Class |
|---|---|---|
| Startup API | `begin()`; queue supplied at `init`; `invalidateAfterFirstRead: true` | SOURCE INSPECTED |
| Session retention | `self.nfcSession` set before `begin()`, cleared on invalidate/cancel | SOURCE INSPECTED |
| Duplicate sessions | `guard state == .ready` before creating | SOURCE INSPECTED |
| Foreground only | No `UIBackgroundModes`, no background task, screen-scoped | SOURCE INSPECTED |
| Cancellation/timeout | `cancel()` + 60 s task; neither produces success | SOURCE INSPECTED |
| Registry suite | Single instance `defaults` for read and write | SOURCE INSPECTED |
| Persisted compatibility | Key `flint.nfc.tags`, same JSON schema — no migration | SOURCE INSPECTED |
| Unavailable suite | `init?` returns nil; coordinator falls back to a refusal | SOURCE INSPECTED |
| Refusal reasons | 19 specific messages; cancellation distinct | SOURCE INSPECTED |
| Safety gates | `startBlockNow` unchanged; target resolution count-based, no fallback | SOURCE INSPECTED |
| URL / network | None in the NFC feature | SOURCE INSPECTED |
| Project inclusion | App target globs `Flint`; test target globs `Tests` — new files included automatically | SOURCE INSPECTED |

**Expected test count: 43** (27 conformance + 7 payload + 6 registry + 3 starter). SOURCE INSPECTED.

**Compile risks that only Xcode can settle:** `didDetectNDEFs` vs `didDetect:` conformance;
`Date.formatted(date:time:)` availability (iOS 15+, target 16 — fine); `@testable import FlintCore`
in the new test files; one test asserting `UserDefaults(suiteName: "")` returns nil.

## 9. iOS build/test blockers

| Blocker | Class |
|---|---|
| No macOS / Xcode / Swift / XcodeGen on this host | BLOCKED BY ENVIRONMENT |
| `com.apple.developer.nfc.readersession.formats` not granted | BLOCKED BY ENVIRONMENT (Account Holder) |
| No provisioning profile containing it; `Signing.local.xcconfig` absent | BLOCKED BY ENVIRONMENT |
| No iPhone 12 pairing possible without a Mac | BLOCKED BY ENVIRONMENT |

## 10. Cross-platform protocol parity

The payload files were **not touched** by remediation — hashes identical to the audit baseline
(`NfcPayload.kt EF2C377C7019`, `FlintNfcPayload.swift CA57E843EE44`). EXECUTED AND PASSED.

| Rule | Android | iOS | Class |
|---|---|---|---|
| MIME | `application/x-flint-nfc` | same | EXECUTED / SOURCE INSPECTED |
| Length | 19 | 19 | EXECUTED / SOURCE INSPECTED |
| Version | `0x01` | `0x01` | EXECUTED / SOURCE INSPECTED |
| Token | 16 bytes | 16 bytes | EXECUTED / SOURCE INSPECTED |
| Flags | ignored on read | ignored on read | EXECUTED / SOURCE INSPECTED |
| CRC | 0x07/init 0/no reflect/xorout 0 over 0..17 | same | EXECUTED / SOURCE INSPECTED |
| Rejection order | length → version → token → CRC | same | EXECUTED / SOURCE INSPECTED |
| UID authentication | none | none | SOURCE INSPECTED |
| CRC authentication | none (documented as corruption only) | none | SOURCE INSPECTED |
| Group fallback | none (count-based) | none | EXECUTED / SOURCE INSPECTED |
| Disabled / deleted | fail closed | fail closed | EXECUTED / SOURCE INSPECTED |

## 11. Security and session engine

- UID is optional metadata, never a lookup or authority key — SOURCE INSPECTED.
- CRC is documented as corruption detection only — SOURCE INSPECTED.
- Unknown/disabled/deleted/empty/malformed all fail closed — EXECUTED (123 tests) and SIMULATED (emulator).
- Android starts through `commitTimer` with fresh `EditorSafety` + prerequisite gate; iOS through
  `startBlockNow` with `validateStartGate` + recovery gate — SOURCE INSPECTED.
- No backend, accounts, analytics or network in the NFC path — SOURCE INSPECTED.
- The token is an identifier, not an authenticator: a cloned sticker carries the same identity. This is
  the accepted design (impact tiered by break level), not a defect.

## 12. Performance and architecture

| Item | Assessment |
|---|---|
| Dependencies | None added: Android reuses existing modules; `FlintCore` has zero package deps |
| Background work | None: reader mode exists only while resumed; no services, no polling |
| Battery | App-wide reader polls only while the tabs are visible — intended, bounded |
| Main-thread work | NDEF write on `Dispatchers.IO`; reads use cached NDEF (in-memory); state writes on main |
| Memory | Registry decode is per-lookup O(n) with n = number of tags (tiny); debounce map grows per token/process |
| Abstractions | Reader arbiter + lifecycle gate is justified for two owners; no speculative layers |
| Remaining MEDIUM (out of scope) | `NfcSessionContextStore.put` is read-then-write in two transactions — cosmetic labels only |
| Remaining LOW (pre-existing) | `NfcReaderLifecycle.state` read on binder / written on main without synchronisation |

## 13. Remaining bugs and risks

| ID | Sev | Item | Class |
|---|---|---|---|
| R-1 | HIGH (for completeness, not a defect) | iOS uncompiled — 43 tests unrun | BLOCKED BY ENVIRONMENT |
| R-2 | MEDIUM | `A-02` has no behavioural test | NOT TESTED |
| R-3 | MEDIUM | Android `NfcSessionStarter` has no unit test of its gate/commit mapping | NOT TESTED |
| R-4 | MEDIUM | `NfcSessionContextStore` non-atomic (cosmetic labels) | SOURCE INSPECTED |
| R-5 | LOW | Pre-existing unsynchronised `NfcReaderLifecycle.state` | SOURCE INSPECTED |
| R-6 | LOW | iOS provenance still `source: .manual` (audit I-04, out of scope) | SOURCE INSPECTED |
| R-7 | LOW | iOS test asserts `UserDefaults(suiteName: "")` returns nil | NOT TESTED |

No CRITICAL or HIGH *source* defect remains.

## 14. Physical-device test preparation

**Android — 44 cases** in `android-ntag215-checklist.md`, sequenced in
`android-physical-execution-plan.md` (program → read-back → register → trigger → verify group →
restart → retest, plus interrupted write, unverified read-back, occupied/read-only tags, duplicate
taps, lifecycle). **All NOT RUN.**

**iPhone 12 — 7 preconditions + 27 cases** in `ios-device-checklist.md`. **All NOT RUN.**

Both remain blocked: no NFC-capable Android phone (the CPH2467 exposes none) and no Mac for iOS.

## 15. Exact Mac / Xcode handoff commands

```sh
# 1. Contract baseline — expect 27 tests, 0 failures
cd nfc-contract/swift-conformance && swift --version && swift test 2>&1 | tee swift-baseline.txt

# 2. Generate, build, test — expect FlintNfcPayloadTests 7, FlintNfcRegistryTests 6,
#    FlintNfcSessionStarterTests 3 (43 with the 27 conformance tests)
make ios-gen
make ios-build
make ios-test

# 3. Usage string in the built plist
plutil -p "$(find ~/Library/Developer/Xcode/DerivedData -name 'Flint.app' -maxdepth 6 | head -1)/Info.plist" \
  | grep NFCReaderUsageDescription

# 4. Entitlement inside the signed app (after the capability is granted)
codesign -d --entitlements :- <path>/Flint.app | grep readersession
```

Account Holder first: portal → App ID `com.flint.peakfocus` → *Near Field Communication Tag Reading*;
record the exact `readersession.formats` array; regenerate the profile; confirm the team in the
untracked `Signing.local.xcconfig`.

## 16. Prioritised next steps

1. **Mac build** (blocks everything iOS): `swift test` → `make ios-gen/build/test`; fix only genuine
   compile errors, each reported.
2. **Entitlement + profile** (Account Holder).
3. **Android physical run** when an NFC phone exists — 44 cases; start with program → read-back → register.
4. **iPhone 12 run** after 1–2 — 27 cases.
5. Optional follow-ups, not blockers: a Robolectric dispatch test for A-02; an `NfcSessionStarter`
   unit test; a deleted-target trigger button in the debug simulator; atomic context-store write.

---

## Answers

1. **Android ready for physical testing?** **Yes** — builds, 123 NFC tests green, lint clean, release isolated. Two behaviours remain device-only.
2. **Does the simulator exercise the production pipeline?** **Yes** — same registry, coordinator, starter and engine. It is not a mock; it cannot bypass validation.
3. **Are the five HIGH fixes still fixed?** **Yes** — A-01 executed; the other four source-verified.
4. **Is Android coverage sufficient?** **Nearly** — strong on protocol/registry/coordinator; weak on binder dispatch, the starter's internal gate, and end-to-end hardware states.
5. **Is iOS source ready for a first Mac build?** **Yes** — the known blocker is fixed; several compile risks remain for Xcode to settle.
6. **Remaining source-level defects?** **None known.** Open items are test/UX gaps, not defects.
7. **Protocol parity preserved?** **Yes** — payload files unchanged; constants and CRC identical.
8. **Safety and commitment checks preserved?** **Yes** — same engine entry points; nothing bypassed.
9. **What needs physical hardware?** Every NFC read/write, reader delivery, write read-back, lifecycle on a real stack, cross-device exchange.
10. **What needs macOS/Xcode?** Compilation, 43 tests, signing, entitlement embedding, installation.
11. **Can we freeze implementation changes?** **Yes** — freeze now; permit only Mac-compile corrections and hardware-found defect fixes.
12. **When hardware arrives?** Mac + entitlement → `swift test` → `make ios-test`; Android phone → 44-case plan starting with program/read-back; then the iPhone 12 27-case plan.

---

## Change record - two device-observed defects fixed (2026-11-20)

Authorised under the freeze rule "defects reproduced on physical hardware". Both were reproduced on
the Galaxy S25 Ultra (SM-S938U1, Android 17) before any edit.

### F-S25-1 - NFC availability did not refresh in place (LOW-MEDIUM)

- **Reproduction:** with NFC off, open Settings > You > NFC tags, tap *Open NFC settings*, enable NFC,
  return with Back. The screen still showed "NFC is turned off." and both actions stayed disabled.
  Evidence: `.qa-evidence` equivalent dump `10-back-same-composition.xml` on the emulator and the
  same behaviour on the S25.
- **Cause:** `availability` was `remember(adapter) { currentAvailability(...) }` - computed once per
  composition, never observed.
- **Fix:** `android-app/feature/feature-nfc/.../NfcTagsScreen.kt` now holds availability as Compose
  state and updates it from (a) the `ACTION_ADAPTER_STATE_CHANGED` broadcast and (b) a lifecycle
  `ON_RESUME` refresh.

### F-S25-2 - tag list could be stale when the screen became visible again (LOW)

- **Reproduction:** the registry was changed by the debug simulator while the NFC screen stayed in
  composition; pressing Back returned to a stale list. Earlier observed as "No tags registered yet"
  after seeding.
- **Cause:** `LaunchedEffect(Unit) { reload() }` ran once per composition.
- **Fix:** the same `DisposableEffect` reloads the registry on `ON_RESUME`, so returning to the screen
  shows current data without re-entry.

### Verification after the fix (same device)

| Check | Before | After |
| --- | --- | --- |
| Enable NFC in Settings, return | "NFC is turned off", actions disabled | no warning, Scan and Program enabled |
| Seed registry elsewhere, return | stale list (S25Tag still shown) | refreshed: S25Tag gone, seeded tags shown |

- `:app:assembleDebug` BUILD SUCCESSFUL (APK 19.0 MB, 21:52).
- `:feature:feature-nfc:lintRelease` BUILD SUCCESSFUL - one pre-existing `GradleDependency` warning,
  no new findings. (Offline lint fails on an uncached `annotation-experimental-1.4.0.aar`; run online.)
- `:core:core-nfc:test` - unchanged module, still green.

### Scope kept

Reader ownership/arbiter rules, the payload contract, the session starter, the registry format and all
iOS files were untouched. Only presentation/refresh behaviour changed.

### F-S25-3 - NFC switched off mid-scan left the scan armed (LOW)

- **Reproduction (S25):** arm *Scan a tag*, switch NFC off in Settings, return. The availability banner
  updated correctly, but the screen still showed "Hold the top of your phone against your Flint
  sticker." with no reader running - the user would wait for a read that cannot happen.
- **Cause:** the reader was disabled by the arbiter, but `scanMode` was never cleared.
- **Fix:** when availability becomes non-Available while `scanMode != null`, clear `scanMode` and
  `programToken`. The availability banner alone explains why, so no duplicate message is shown.
- **Verified:** armed -> NFC off -> return shows the banner once, the "hold" prompt is gone, and
  Scan is available again.

### Final device verification of all three (S25 Ultra, 21:50-22:15)

| Check | Result |
| --- | --- |
| Enable NFC from the app's settings button, return | live update, no re-entry |
| Registry changed elsewhere, return | list refreshes |
| NFC off mid-scan | scan cancelled, banner explains |
| Block released at session end (22:03) | Chrome opened normally |
| `:app:assembleDebug` after each change | BUILD SUCCESSFUL |
| `:feature:feature-nfc:lintRelease` | one pre-existing warning, nothing new |

