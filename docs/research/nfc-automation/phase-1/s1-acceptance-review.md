# S1 — Acceptance review (code review, no changes made)

**Scope:** review of the S1 diff only. **No production file was modified during this review.**
**Worktree:** `feat/nfc-phase1-s2` @ `491afca`. Original tree untouched.

---

## 1. Diff under review

```
 android-app/app/build.gradle.kts                                | 1 +
 android-app/app/src/main/AndroidManifest.xml                    | 6 ++++++
 android-app/app/src/main/kotlin/.../MainActivity.kt             | 11 ++++++++++-
 android-app/feature/feature-settings/.../SettingsScreen.kt      | 9 +++++++++
 android-app/settings.gradle.kts                                 | 2 ++
 5 files changed, 28 insertions(+), 1 deletion(-)
```

Plus two new modules: `core/core-nfc` (4 sources, 3 test files) and `feature/feature-nfc`
(1 source file).

**The single deletion is** the one-line `private enum class Detail { QuickBlock, Account }` →
`{ QuickBlock, Account, Nfc }`. Nothing else was removed.

---

## 2. Check 1 — Does the diff match what S1 claimed?

| Claimed | Found | Verdict |
| --- | --- | --- |
| Capability detection | `NfcCapability.classify` + binding call in `currentAvailability` | ✅ |
| Graceful no-NFC handling | `NfcAvailability.Unsupported` branch; no retry affordance | ✅ |
| Adapter/enabled checks | both signals passed; `Disabled` branch | ✅ |
| Foreground reader lifecycle | `NfcReaderLifecycle` state machine; enable on enter, disable on dispose | ✅ (see F-1) |
| Safe lifecycle transitions | `DisposableEffect` pair; no duplicate enable | ⚠️ partial (F-1) |
| Minimal entry point + honest states | Settings row → `Detail.Nfc` → `NfcScanScreen` | ✅ |
| Unit tests | 26 tests, 0 failures | ✅ |

No claim in the S1 report is unsupported by the diff.

---

## 3. Check 2 — Architecture and naming conventions

| Convention (existing) | New code | Match |
| --- | --- | --- |
| `core/core-model` = pure-Kotlin JVM (`libs.plugins.kotlin.jvm`, Java 17, `junit`) | `core/core-nfc` — identical | ✅ |
| `feature/feature-settings` = `android.library` + `kotlin.android` + `kotlin.compose`, `compileSdk 35`, `minSdk 23`, `jvmTarget 17` | `feature/feature-nfc` — identical | ✅ |
| Namespace `com.flint.peakfocus.<area>.<name>` | `com.flint.peakfocus.core.nfc`, `com.flint.peakfocus.feature.nfc` | ✅ |
| Module registered in `android-app/settings.gradle.kts` with a trailing comment | both registered, commented | ✅ |
| Feature modules consumed by `:app` via `implementation(project(...))` | same | ✅ |
| Optional settings rows pass a nullable callback (`onAccount`) | `onNfc: (() -> Unit)?` | ✅ |
| Screens take `modifier: Modifier = Modifier` | `NfcScanScreen(onBack, modifier)` | ✅ |
| Shared UI primitives from `core-common` (`FlintScreenHeader`, `FlintSpacing`) | uses `FlintScreenHeader` | ✅ |

One stylistic deviation, deliberate: `feature-nfc` contains **no** `AndroidManifest.xml`, because it
declares no components. Fine for a library module.

---

## 4. Check 3 — No session-engine / protection / streaks changes

| Check | Result |
| --- | --- |
| `git diff --stat` touches only 5 files (4 build/config/nav + 1 settings row) | ✅ |
| NFC modules reference `BlockRule`, `BlockRulesStore`, `EditorCommitment*`, `BlockDecisionEngine`, `ActiveRules*`, `core.datastore`, `core.history`, `blocking` | **0 matches** |
| `android-app/blocking/**`, `core/core-history/**`, `core/core-model/**` changed | **clean** |
| `TimerViewModel.kt`, `TimerScreen.kt`, `TimerArming*` changed | **no** |
| Streaks files (any) changed | **no** |
| `ios-app/**` changed | **clean** |

**Conclusion: no engine, protection-policy, or streaks behaviour was altered.** The NFC modules
cannot start a session — they import nothing that could.

---

## 5. Check 4 — Reader mode on lifecycle exits

| Exit path | Reader disabled? | Evidence |
| --- | --- | --- |
| "Done" button (`onBack`) | ✅ | `detail = null` → composition disposed → `onPause()` → `DisableReaderMode` |
| System Back | ✅ | MainActivity `BackHandler` clears `detail` → same dispose path |
| Activity recreated (rotation) | ✅ (by recreation) | old composition disposed before the new one enables |
| Process death | n/a | the OS releases the session |
| **Activity backgrounded (Home/Recents)** | ⚠️ **not explicitly** | composition is not disposed; the registration survives until the activity is destroyed. Android stops dispatching while not resumed, so no scanning occurs — but the reader is not *explicitly* disabled |

### F-1 (Medium) — `onAvailabilityChanged` is implemented, tested, and **never wired**

`NfcReaderLifecycle.onAvailabilityChanged` exists and has three passing tests, but **no production
code calls it** (grep: only the class and its test). Consequences:

1. **Stale availability.** `availability` is computed once via `remember(adapter)`. If the user taps
   *Open NFC settings*, enables NFC, and returns, the screen still says "NFC is turned off." The
   inverse is worse: if they switch NFC **off** while the screen is open, the UI keeps saying
   "Waiting for a tag…".
2. **"Switched off mid-scan" is not delivered.** The pure machine handles it; the binding never
   asks. The tested guarantee is currently dead code.

**Recommended fix (S1.1, not applied):** observe the host lifecycle in `NfcScanScreen` —

```kotlin
val owner = LocalLifecycleOwner.current
DisposableEffect(owner, adapter, activity) {
    val observer = LifecycleEventObserver { _, event ->
        when (event) {
            ON_RESUME -> apply(lifecycle.onResume(currentAvailability(context, adapter)), …)
            ON_PAUSE  -> apply(lifecycle.onPause(), …)
            else -> Unit
        }
    }
    owner.lifecycle.addObserver(observer)
    onDispose { owner.lifecycle.removeObserver(observer); apply(lifecycle.onPause(), …) }
}
```

This closes both gaps at once (backgrounding + availability refresh) and uses the already-tested
API. **Not implemented here — review only.**

### F-2 (Low) — `status` is not cleared when availability changes

Cosmetic: a previous result line can persist across a state change. Folded into the F-1 fix.

---

## 6. Check 5 — Malformed and non-Flint tags cannot trigger anything

| Path | Behaviour |
| --- | --- |
| No NDEF tech | `describe` returns a string; no side effect |
| No cached message | returns a string |
| No record with our MIME | "Not a Flint tag (different record type)" — **no URI is opened** |
| Wrong length / version / CRC / all-zero token | `NfcPayloadResult.NotFlint` → string only |
| Any successful decode | `FlintTag(token)` → string only; token not displayed |

**Structural proof:** the module contains **no** reference to any store, engine, or session API
(§4), and the callback's only effect is `status = …`. There is no code path from a tag to an
action. Execution is not merely guarded — it does not exist yet.

---

## 7. Check 6 — No-NFC vs NFC-disabled stay distinct

| Layer | Distinct? |
| --- | --- |
| Contract (`NfcAvailability`) | ✅ separate types |
| Classification | ✅ `Unsupported` when feature/adapter missing; `Disabled` only when both present and `isEnabled == false` |
| UI copy | ✅ "doesn't have NFC hardware" (no retry) vs "NFC is turned off" + Open settings |
| Tests | ✅ `NfcCapabilityTest` includes "Disable and Unsupported are never conflated" |
| Device evidence | ⚠️ **`Unsupported` verified on the emulator; `Disabled` has never been seen on any device** (the emulator has no NFC service to disable) → F-2 |

---

## 8. Check 7 — Merged manifest

Verified against the built artifact
(`app/build/intermediates/merged_manifest/debug/processDebugMainManifest/AndroidManifest.xml`):

| Check | Result |
| --- | --- |
| `android.permission.NFC` | ✅ present |
| `android.hardware.nfc` with `required="false"` | ✅ present |
| **`android.nfc.action.*` intent filters** | **0** |
| New exported component from S1 | **none** (`feature-nfc` declares no components at all) |

Exported components in the merged manifest (all **pre-existing**, none NFC):
`MainActivity`, `GlanceFixtureActivity` (debug), `SetBlocklistReceiver`, `FlintGlanceWidgetReceiver`,
`GlanceRemoteViewsService`, three Firebase-auth activities/services (debug-only dependency),
`PreviewActivity` (Compose tooling), `ComponentActivity`, `SystemJobService`, `DiagnosticsReceiver`,
`ProfileInstallReceiver`.

**The forged-intent / MIME-competition / task-injection surface remains zero.**

---

## 9. Check 8 — Test coverage and untested lifecycle edges

### 9.1 Covered (26 tests, JVM, executed)

| Area | Tests |
| --- | --- |
| Capability classification (4 states + distinctness) | 5 |
| Reader lifecycle (enable once, disable on pause, re-enable, no-enable when off/absent, mid-scan off, no double enable, tag accepted only while scanning) | 11 |
| Payload (KAT `0xF4`, layout, shared vector, round trip, length, version, 152-bit corruption, all-zero token, flags, encode guards) | 10 |

### 9.2 Not covered (Android-boundary helpers)

| Item | Why | Needed |
| --- | --- | --- |
| `currentAvailability(context, adapter)` | needs `Context`/`NfcAdapter` | Robolectric test |
| `describe(Tag)` | needs a `Tag`/`NdefRecord` | Robolectric test |
| `apply(commands, …)` | needs a real adapter | instrumented test |
| Compose state transitions | needs Compose UI test | `createComposeRule` |
| **F-1 wiring** | does not exist yet | implement, then test |

### 9.3 Untested lifecycle edge cases (ordered by risk)

| # | Edge case | Current behaviour | Risk |
| --- | --- | --- | --- |
| E-1 | **Home/Recents while the screen is open** | reader registration survives; platform stops dispatch | Medium — safe but not explicit (F-1) |
| E-2 | **NFC toggled off/on while the screen is open** | UI and reader never re-evaluated | Medium (F-1) |
| E-3 | **`Disabled` state** | never observed on any device | Medium (F-2) |
| E-4 | Configuration change (rotation) | dispose→enable by recreation; untested | Low |
| E-5 | Repeated callbacks for one tag (held in field) | `status` re-set; no side effects | Low now, **must debounce in S3** |
| E-6 | Callback arriving during dispose | ignored via `onTagReceived()` check; race untested | Low |
| E-7 | Very large NDEF / multiple records | only the first matching record is used | Low |
| E-8 | `Ndef.get` throwing `IOException` | not caught — would propagate to the platform callback | **Low–Medium** (worth a try/catch) |
| E-9 | Process death mid-scan | OS clears | n/a |
| E-10 | Accessibility: TalkBack on the new screen | not verified | Medium for release |

### F-3 (Low) — `describe()` does not catch exceptions from `Ndef.get`

A tag that reports NDEF support but fails on read could throw inside the reader callback. The
callback is invoked on a binder thread; an uncaught exception would be logged and the tag dropped,
but wrapping it is cheap and keeps behaviour predictable. **Not changed here.**

### F-4 (Info) — entry point is visible even when `Unsupported`

Deliberate for S1 so the honest state is reachable and testable (the emulator run depends on it).
Before release, decide whether to hide the row when `Unsupported` (the copy already supports both).

---

## 10. Verdict

| Check | Outcome |
| --- | --- |
| 1. Diff review | ✅ matches the S1 report |
| 2. Conventions | ✅ consistent with `core-model` / `feature-settings` |
| 3. No engine/protection/streaks change | ✅ verified (0 symbol references) |
| 4. Reader disabled on lifecycle exit | ⚠️ **composition exits only — F-1** |
| 5. Malformed / non-Flint tags | ✅ no execution path exists |
| 6. No-NFC vs disabled distinct | ✅ code + tests; ⚠️ `Disabled` unverified on device |
| 7. No exported NFC surface | ✅ 0 intent filters |
| 8. Coverage | ✅ pure logic; ⚠️ Android-boundary + E-1/E-2/E-3 gaps |

**Accepted as a software foundation, with F-1 recommended before S3 merge** — S3 will put an
execution path behind this screen, at which point a stale "NFC is on" state and an un-refreshed
availability become user-visible correctness issues rather than cosmetic ones.

---

## 11. Not done in this review

No production file changed. No tests added. No commit, push, reset, clean, stash or amend.
