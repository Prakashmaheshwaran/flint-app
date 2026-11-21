# Cross-platform NFC audit — Android + iOS (Phase 1)

Five independent agents (A–E) audited the frozen tree. This document synthesises their findings,
records where I **rejected** or **downgraded** claims after verifying source myself, and states what
is executed evidence versus inspection.

**Nothing was modified. No build or device test is claimed that did not run.**

---

## 1. Executive summary

The NFC feature is **architecturally sound and protocol-correct on both platforms**, but it is **not
yet shippable** and **not ready for physical testing on iOS**.

Three independent classes of problem survived verification:

1. **iOS likely does not compile.** `NfcScanModel.swift:82` calls `nfcSession.start(queue: .main)`;
   `NFCNDEFReaderSession` is started with `begin()`. No `begin()` exists anywhere in the file.
2. **Android NFC crashes on API 23–25.** `NfcTagRegistry.kt` uses `java.util.Base64` (API 26+) inside
   a **pure JVM module**, so Android lint cannot flag it and the JVM unit tests pass. On Android
   6.0–7.1 every registry read/write throws `NoClassDefFoundError`.
3. **Android mutates Compose state from the NFC binder thread**, in the exact flow that shows the
   registration form — a scan can be silently swallowed.

On top of those: the iOS registry **writes to a different suite than it reads** (so its own tests
would fail), and iOS **collapses every session-start failure into one generic message**, losing the
specific safety reasons Android surfaces.

What is genuinely good, and verified: the wire protocol is byte-identical across Android/Kotlin/Swift
with the same rejection order; there is exactly **one** session engine on each platform; UID and CRC
are never treated as authentication; nothing falls back to the current group; there is no backend.

## 2. Final verdict

# `IMPLEMENTED BUT REQUIRES FIXES`

Not "minor issues": two defects break supported configurations, and one likely blocks the iOS build.
The design does not need rethinking — the fixes are small and local (see §15).

## 3. Git and worktree integrity

| Item | Value |
|---|---|
| Worktree | `C:\Users\diino\Desktop\Contributions\flint-nfc-phase1` (dedicated NFC worktree ✅) |
| Branch / HEAD | `feat/nfc-phase1-s2` / `491afca`, **0 commits ahead** |
| Working tree | 202 entries (`-uall`); 9 iOS (7 new + 2 modified), 44 Android |
| Primary checkout | `flint-app` untouched (`49/9/16`) |
| Actions | No checkout, reset, clean, stash, rebase, commit, push or source edit |

## 4. Delegation and individual findings

| Agent | Scope | Verdict | Notes |
|---|---|---|---|
| **A** Android specialist | core-nfc, feature-nfc, datastore, starter, manifest, MainActivity | **Conditionally sound** | Found the Base64/minSdk crash and the off-main Compose writes |
| **B** iOS specialist | FlintCore `*Nfc*`, `Features/NFC/*`, project/entitlements, tests | **Not build-ready** | Found `start(queue:)`, registry suite split, availability conflation, deprecation risk |
| **C** Protocol/security | Java/Kotlin/Swift + both apps | **Parity holds** | No security defect; documents deliberate asymmetries |
| **D** Integration/product | Trigger → engine on both platforms, 13 requirements | **Partial** | Found generic iOS error mapping; `.manual` provenance |
| **E** QA/coverage | Executed Gradle, audited tests | **Coverage good on Android, absent on iOS** | Confirmed 117/0; flagged timeout gap and debug-variant EOF failure |

### Claims I rejected or downgraded after verifying source

| Claim | My ruling | Evidence |
|---|---|---|
| D: "stale `scannedTokenHex` risks being reused" (MEDIUM) | **REJECTED** | `begin()` clears `outcome` and `scannedTokenHex` at `NfcScanModel.swift:74-75`; every scan starts there |
| D: "NFC start omits `requestEvaluation()`, enforcement may not apply" (LOW) | **DOWNGRADED to informational** | `ActiveRulesBridge.start` continuously collects `store.changes` and publishes to `ActiveRulesHolder` (`ActiveRulesBridge.kt:43-52`); the nudge is a re-check, not delivery |
| B: "`didDetectNDEFs` insufficient" (compile demand) | **DOWNGRADED** to runtime risk | Deprecated methods still satisfy Obj-C protocol requirements; only Xcode can settle it |
| E: "core-nfc 117 tests executed" | **CLARIFIED** | The QA re-run found the task **UP-TO-DATE**; 117/0 comes from the last executed run's XML |

## 5. Android implementation assessment

**Verified good:** hardware/adapter detection with a three-state model; `FLAG_READER_NFC_A` reader mode
with **no** `SKIP_NDEF_CHECK` (so `cachedNdefMessage` is populated — correct for NTAG215/ISO14443-A);
strict payload/CRC/token gates; count-based target resolution; single start-only port into
`commitTimer`; start-only by type; no exported NFC surface; no lock operation in the writer; cosmetic
context store isolated from rules.

**Defects:**

| ID | Sev | Finding | Evidence |
|---|---|---|---|
| **AN-1** | **HIGH** | `java.util.Base64` (API 26+) in a **JVM** module, app `minSdk = 23`. Registry encode/decode throws on Android 6.0–7.1 → tag management dead on supported devices. Lint cannot see it; JVM tests pass. | `NfcTagRegistry.kt:3,141,145`; `core-nfc/build.gradle.kts` (`kotlin.jvm`); `app/build.gradle.kts` (`minSdk = 23`) |
| **AN-2** | **HIGH** | Compose state written from the `NfcAdapter.ReaderCallback` binder thread: `scanMode`, `programToken`, `writing`, `message`, `pendingToken`. A scan can be dropped without recomposition. | `NfcForegroundReader.kt:76-78` → `NfcTagsScreen.kt:125-143,153-163` |
| **AN-3** | MEDIUM | `NfcSessionContextStore.put` is read-then-write in two transactions; concurrent starts can lose a cosmetic label. | `NfcSessionContextStore.kt:22-27,45-54` |
| **AN-4** | LOW | "Scan a tag" with an already-registered tag **starts a session** from the management screen rather than opening its details. | `NfcTagsScreen.kt:125-136` |
| **AN-5** | LOW | `lastTapAt` grows for process lifetime (no eviction). | `NfcTriggerCoordinator.kt:69,120` |

## 6. iOS implementation assessment

**Verified good:** correct NDEF record matching (`.media` + MIME as `Data`→`String`); type-level
`readingAvailable`; `invalidateAfterFirstRead`; cancellation/timeout never produce success; no
background modes, no URL opening, no UID trust; coordinator is count-based with in-flight guard and
debounce; start goes through the real `startBlockNow`.

**Defects:**

| ID | Sev | Finding | Evidence |
|---|---|---|---|
| **IOS-1** | **HIGH (build)** | `nfcSession.start(queue: .main)` — no such API; must be `begin()`. The only start call in the file. | `NfcScanModel.swift:82,111` |
| **IOS-2** | **HIGH** | Registry `write` is `static` and hardcodes the app-group suite while reads use the instance suite. Custom-suite registries read one place and write another → **its own tests should fail** (2 of 7 predicted). | `FlintNfcRegistration.swift:105-110,177-181` vs `:118-120` |
| **IOS-3** | **HIGH** | Every `startBlockNow` error becomes "Couldn't start the session. Nothing was changed." — resume-protection, capacity, replacement-wait and confirmation reasons are discarded. Android keeps specific text. | `FlintNfcSessionStarter.swift:53-55` |
| **IOS-4** | MEDIUM | NFC starts are recorded with `source: .manual` and no `requestID`; history shows them as manual, and controller idempotency/confirmation semantics are unreachable. | `FlintNfcSessionStarter.swift:45-55`; compare `FlintShortcutsRunner.swift:111-114` |
| **IOS-5** | MEDIUM | `NfcAvailability` is declared but unused; "unavailable" is one bucket regardless of cause. | `NfcScanModel.swift:21-25,76-79` |
| **IOS-6** | LOW | Timeout task is not actor-isolated; state mutated from several paths without `@MainActor`. | `NfcScanModel.swift:114-122,70-106` |
| **IOS-7** | LOW | Duration `Stepper` hides its value (`labelsHidden`) with no adjacent number. | `NfcTagsView.swift:66-67,246-247` |
| **IOS-8** | LOW | `remove()` swallows write failure (`try?`), unlike other mutators. | `FlintNfcRegistration.swift:167` |

## 7. Shared protocol and security

**Parity: PASS on every rule**, including the rejection order (length → version → zero-token → CRC).
Independent re-derivation of CRC-8/ATM (poly `0x07`, init 0, no reflect, xorout 0) agrees in Kotlin,
Java and Swift, with the `0xF4` known answer.

| Requirement | Result |
|---|---|
| Exact 19 bytes | ✅ both |
| MIME `application/x-flint-nfc` | ✅ both |
| Byte layout / flags ignored on read / writers emit 0 | ✅ both |
| Unknown/future version rejected | ✅ both |
| Zero token rejected | ✅ both |
| Malformed fails closed | ✅ both |
| **UID never authentication** | ✅ (UID is optional metadata only) |
| **CRC never authentication** | ✅ explicitly documented as corruption detection |
| CSPRNG tokens | ✅ Android `SecureRandom`; iOS has **no writer** at all |
| No fallback on missing group | ✅ count-based, 0 matches → refused |
| Disabled never triggers | ✅ both |
| No backend/authorization system | ✅ |

Deliberate asymmetries (not defects): reason enums differ; registries are **platform-local formats**
(Android tab/Base64 text, iOS JSON in the App Group suite); provisioning is Android-only.

## 8. Session-engine integration

Both platforms use the existing engine — no second engine, no duplicated business logic:

- **Android:** `NfcSessionStarter` reuses fresh `EditorSafety`, `timerPrerequisiteFailure`,
  `ProtectionClock` and `commitTimer` — the same collaborators as `TimerViewModel.start`.
- **iOS:** `FlintNfcSessionStarter` calls `FlintSessionController.startBlockNow`, inheriting
  `validateStartGate`, recovery gate, protection policy, Harder logic and authority commit.

Weaknesses are **feedback and provenance**, not gating: IOS-3 and IOS-4.

## 9. Android / iOS comparison

| Capability | Android | iOS | Parity |
|---|---|---|---|
| NFC availability | 3-state, feature+adapter+enabled | 1 bucket ("unavailable") | **Differs** (IOS-5) |
| Tag scanning | reader mode, app-wide + screen | `NFCNDEFReaderSession`, screen only | Equivalent within platform limits; Android also works app-wide |
| NDEF reading | `cachedNdefMessage` | `didDetectNDEFs` | Parity |
| MIME validation | exact | exact | Parity |
| Payload parsing | 19-byte strict | 19-byte strict | Parity |
| CRC validation | CRC-8/ATM 0..17 | same | Parity |
| Token validation | canonical 32-hex, non-zero | same | Parity |
| Registration lookup | DataStore registry | App Group registry | Parity (storage differs) |
| Group assignment | explicit + validated | explicit + validated | Parity |
| Disabled-tag handling | `NoOpDisabled` | `.noOpDisabled` | Parity |
| Deleted-group handling | `NoOpDeletedTarget`, no fallback | `.noOpDeletedTarget` | Parity |
| Session initiation | `commitTimer` | `startBlockNow` | Parity (both real engine) |
| Safety checks | fresh safety + prerequisite gate | `validateStartGate` + recovery | Parity |
| Cancellation | rethrown; no start | invalidate; never success | Parity |
| Error feedback | **specific** reasons | **generic** single message | **Differs** (IOS-3) |
| Persistence | DataStore, survives restart (verified on emulator) | App Group JSON (bug in suite handling) | **Differs** (IOS-2) |
| Tag programming | **yes** (`NfcTagWriter`, verified decision logic) | **none** (by design) | Intentional asymmetry |

## 10. Product requirement compliance

| # | Requirement | Android | iOS |
|---|---|---|---|
| 1 | Register a sticker | ✅ (emulator-verified UI; writer unverified on hardware) | ⚠️ source only; registry bug affects tests |
| 2 | Assign a group | ✅ | ✅ |
| 3 | Correct group triggers | ✅ count-based | ✅ count-based |
| 4 | Existing safety rules apply | ✅ same gate + commit | ✅ same controller |
| 5 | Unknown rejected | ✅ | ✅ |
| 6 | Invalid rejected | ✅ | ✅ |
| 7 | Disabled no-op | ✅ | ✅ |
| 8 | Deleted group no-op | ✅ | ✅ |
| 9 | Reassignment | ✅ (emulator-verified) | ✅ source |
| 10 | Persistence | ✅ (2 cold restarts, emulator) | ⚠️ IOS-2 |
| 11 | Clear feedback | ✅ | ❌ IOS-3 |
| 12 | No duplicate sessions | ✅ debounce + in-flight + engine (emulator) | ⚠️ static only |
| 13 | Fully local | ✅ | ✅ |

## 11. Tests: what actually ran

| Suite | Result | Status |
|---|---|---|
| `:core:core-nfc:test` | **117 tests, 0 failures** (10 suites) | PASSED (last executed run; QA re-run found task up-to-date) |
| `:core:core-datastore:test` | 344 tests, **3 failed** | KNOWN BASELINE (DataStore file locks; 2× `IOException` at `FileStorage.kt:114`, 1 assertion) |
| NFC datastore tests | `NfcTagStoreTest` 4/0, `NfcSessionContextStoreTest` 6/0 | PASSED |
| `:feature:feature-blocklist:test` (release) | 241 tests, **1 failed** (`AppDetailCopyTest`, JDK CLDR) | KNOWN ENVIRONMENT |
| `:feature:feature-blocklist:test` (debug) | task failed with `java.io.EOFException` | **ENVIRONMENT ARTEFACT** — torn result file after the earlier disk-full event; needs a clean re-run |
| iOS conformance (27) + `FlintNfcPayloadTests` (7) = **34** | **0 executed** | BLOCKED (no macOS/Xcode/Swift) |

**Coverage gaps (highest value):** timeout handling; hardware-unavailable *at interaction time*;
`NfcSessionStarter` unit tests; "session already running" against the real engine; whole
`NfcScanModel` (the only CoreNFC code) has **zero** tests; iOS MIME-mismatch and deleted-group cases.

**Predicted iOS failure (not executed):** with IOS-2, `add()` writes to the app-group suite while
`get()` reads the per-test suite, so `testDisabledTagNeverTriggersASession` and
`testDebounceSuppressesRapidRetaps` should fail with `.noOpUnknown` instead of their expected
outcomes.

## 12. Optimization review

No unnecessary dependencies (Android reuses existing modules; FlintCore has **no** package deps).
Memory and battery are correctly tied to the resumed lifecycle. Only material items:

1. **AN-3** non-atomic cosmetic store — merge into one `edit`.
2. **AN-5** unbounded debounce map — prune entries older than the window.
3. **IOS-6** timeout task isolation — `@MainActor` the model or marshal consistently.
4. Android `NfcTagStore.get()` decodes the whole document per lookup; fine at Phase-1 scale, worth
   revisiting only if registries grow.

Not recommended: extracting a shared cross-platform abstraction for the registries. The formats and
containers are intentionally platform-local; unifying them would add complexity for no user value.

## 13. Bugs and blockers (ranked)

| # | Sev | Item | File |
|---|---|---|---|
| 1 | **HIGH** | iOS session never starts (`start(queue:)`) | `NfcScanModel.swift:82` |
| 2 | **HIGH** | Android registry crashes on API 23–25 (`java.util.Base64`) | `NfcTagRegistry.kt:3,141,145` |
| 3 | **HIGH** | Android off-main Compose writes in the scan flow | `NfcTagsScreen.kt:125-163` + `NfcForegroundReader.kt:76-78` |
| 4 | **HIGH** | iOS registry writes to the wrong suite | `FlintNfcRegistration.swift:177-181` |
| 5 | **HIGH** | iOS discards specific session-refusal reasons | `FlintNfcSessionStarter.swift:53-55` |
| 6 | MEDIUM | iOS provenance `.manual`, no requestID | `FlintNfcSessionStarter.swift:45-55` |
| 7 | MEDIUM | iOS availability states conflated | `NfcScanModel.swift:21-25,76-79` |
| 8 | MEDIUM | Android cosmetic store not atomic | `NfcSessionContextStore.kt:22-27` |
| 9 | LOW | Android scan-to-start from management screen | `NfcTagsScreen.kt:125-136` |
| 10 | LOW | iOS timeout not actor-isolated / stepper label / swallowed remove error | `NfcScanModel.swift:114-122`, `NfcTagsView.swift:66`, `FlintNfcRegistration.swift:167` |

No CRITICAL security finding. No data-corruption path found.

## 14. Physical-device readiness

| Layer | Android | iOS |
|---|---|---|
| Source | ✅ complete except AN-1/AN-2 | ❌ IOS-1 blocks build |
| Build | ✅ debug+release built earlier | ❌ never built |
| Signing | n/a (APK) | ❌ no team, no profile, **no NFC entitlement** |
| Simulator | n/a | ❌ no runtime |
| Physical | ❌ no NFC-capable test phone (OnePlus Nord CE 3 Lite CPH2467 exposes none); NTAG215 not yet exercised | ❌ iPhone 12 available, but nothing to install; **no Mac** |

## 15. Remediation plan (ordered, all small)

1. **IOS-1** — replace `start(queue: .main)` with `begin()`. One line. *Blocks everything on iOS.*
2. **IOS-2** — make `write` an instance method using `self.defaults`; route `remove` through it. Then
   re-run the 7 tests.
3. **AN-1** — replace `java.util.Base64` with an API-23-safe base64url implementation (or a small
   local codec). Keep the on-disk format identical so existing tags still load.
4. **AN-2** — marshal `onTag`/`onReading` to `Dispatchers.Main.immediate` before touching Compose
   state.
5. **IOS-3** — map `FlintSessionError` cases to distinct messages (Android already does this).
6. **IOS-4** — add an `.nfc` source case (or reuse `.shortcut`) and pass a `requestID`.
7. **AN-3** — single-transaction `put`/`removeExcept`.
8. Medium/low items as capacity allows. Then re-run: `:core:core-nfc:test`, a clean
   `:feature:feature-blocklist:testDebugUnitTest`, and on a Mac `swift test` (27) + `make ios-test` (7).

**Source freeze note:** items 1–5 are genuine defects, but they are *not* yet authorised changes —
this audit was read-only. Each needs explicit approval before editing.

## 16. Explicitly unverified

- Any iOS compilation, linking, or test execution (34 tests).
- The Apple NFC entitlement, provisioning profile and signed entitlements.
- Any physical NFC read or write, on either platform.
- Android reader-mode delivery, callback threading and the app↔screen handover on real hardware.
- The NTAG215 write path, read-back, `UnverifiedWrite`, interrupted writes, locked/occupied tags.
- Android API 23–25 runtime behaviour (AN-1 is a source-level prediction; a device would confirm it).
- Cross-device Android→iOS tag exchange.
- Duplicate prevention under real NFC re-delivery, and process-death persistence on iOS.
- Whether `didDetectNDEFs` alone is accepted by the target SDK.

---

## Answers to the twelve questions

1. **Android complete?** Substantially yes — but AN-1 and AN-2 are real defects in supported
   configurations.
2. **iOS complete?** No. A likely compile blocker, a registry bug, and weak error reporting.
3. **Same protocol?** Yes — byte-identical, same rejection order, same CRC.
4. **Every Phase-1 requirement?** No: iOS requirement 11 fails, requirement 12 is unproven.
5. **Secure?** Yes at design level. UID/CRC are not authentication; everything fails closed; local only.
6. **Integrates with the engine?** Yes — one engine per platform, same gates, no bypass.
7. **Optimised?** Broadly. Three small improvements, no redesign.
8. **Bugs or missing functionality?** Five HIGH-severity defects (two Android, three iOS) plus mediums.
9. **Actually tested?** Android unit suites (117/0), datastore (344/3 known), blocklist (241/1 known),
   plus the earlier emulator QA run. iOS: nothing.
10. **Untested?** All physical NFC, all iOS build/tests/signing, real lifecycle and delivery.
11. **Ready for physical testing?** Android: after AN-1/AN-2. iOS: after IOS-1/IOS-2 **and** a Mac
    with the entitlement.
12. **Fix before release?** Items 1–5 in §15, minimum.

## Decision

**We still need engineering work before physical-device testing — but it is small and local.**

Android needs two fixes (base64 API level, main-thread dispatch) before a phone run is meaningful.
iOS needs a Mac plus three fixes before it can even be installed. The protocol, the security model
and the engine integration — the parts that are expensive to get wrong — are already correct and
mutually consistent.
