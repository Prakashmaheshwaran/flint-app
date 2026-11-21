# S1.1 — Lifecycle fix (F-1) and NDEF exception handling (F-3)

**Status:** implemented in the isolated worktree; compiled, unit-tested, emulator-verified.
**S3 not started.** No session execution, no tag resolution, no engine changes.

---

## 1. Exact changed files

| File | Change |
| --- | --- |
| `android-app/feature/feature-nfc/src/main/kotlin/com/flint/peakfocus/feature/nfc/NfcScanScreen.kt` | **rewritten** — lifecycle observer, adapter-state receiver, initial sync, safer disposal, delegates tag reading to the pure description boundary |
| `android-app/core/core-nfc/src/main/kotlin/com/flint/peakfocus/core/nfc/NfcTagDescription.kt` | **new** — pure description boundary with exception handling |
| `android-app/core/core-nfc/src/test/kotlin/com/flint/peakfocus/core/nfc/NfcTagDescriptionTest.kt` | **new** — 11 tests |
| `android-app/core/core-nfc/src/test/kotlin/com/flint/peakfocus/core/nfc/NfcReaderLifecycleTest.kt` | **+7 tests** (repeated events, disposal, flapping availability, late callbacks) |

No other file changed. `git status` still shows only the S1 module directories as untracked, so it
cannot show a per-file diff between S1 and S1.1 — this table is the authoritative list.

**Unchanged:** build files, manifest, `MainActivity`, `SettingsScreen`, the state machine
(`NfcReaderLifecycle.kt`), `NfcCapability.kt`, `NfcPayload.kt`, and every engine/blocking file.

---

## 2. F-1 — Activity lifecycle integration

### 2.1 Wiring

`NfcScanScreen` now attaches a `LifecycleEventObserver` to `LocalLifecycleOwner`:

| Event | Action |
| --- | --- |
| `ON_RESUME` | recompute availability → `reader.onResume(availability)` → apply commands |
| `ON_PAUSE` | `reader.onPause()` → disable immediately |
| `ON_DESTROY` | `reader.onPause()` again (idempotent) |
| composition dispose | remove observer, unregister receiver, `onPause()` (extra safety net) |

### 2.2 Composition created while already resumed

`DisposableEffect` runs *after* composition, and the Activity may already be `RESUMED` — in which
case no `ON_RESUME` will arrive and the reader would never start. The effect therefore performs an
initial sync when `lifecycle.currentState.isAtLeast(RESUMED)`.

### 2.3 Returning from system NFC settings

The Disabled state's button opens `Settings.ACTION_NFC_SETTINGS`. Leaving and returning fires
`ON_PAUSE` → `ON_RESUME`; the resume path **recomputes** availability rather than trusting the value
captured at first composition, so the screen flips to Available correctly.

### 2.4 NFC switched off while the screen is open — lifecycle alone is **not** enough

Toggling NFC from Quick Settings does **not** pause the Activity, so `ON_PAUSE` never fires and the
observer cannot see it. Verified against the platform: `NfcAdapter.ACTION_ADAPTER_STATE_CHANGED`
exists and is the supported notification. The screen registers a **context-registered**
`BroadcastReceiver` (on `applicationContext`, `RECEIVER_NOT_EXPORTED` on API 33+) that:

1. recomputes availability,
2. updates the UI state, and
3. applies `reader.onAvailabilityChanged(...)` — which disables the reader and moves the state
   machine to `IDLE`.

This is the one place where a broadcast is genuinely required; it is scoped to the screen's
lifetime and unregistered on dispose.

### 2.5 Requirements mapping

| Requirement | Implementation |
| --- | --- |
| ON_RESUME recomputes and enables only when appropriate | `syncFromPlatform()` → `onResume(availability)` (only `Available` enables) |
| ON_PAUSE disables immediately | `stopScanning()` |
| ON_DESTROY/disposal removes observers and disables | observer removed, receiver unregistered, `onPause()` |
| Never enable twice | `NfcReaderLifecycle.onResume` returns no command while `SCANNING` |
| Ignore callbacks after scanning stopped | `reader.onTagReceived()` gate in the callback |
| Returning from NFC settings | availability recomputed on resume |
| NFC off while open | `ACTION_ADAPTER_STATE_CHANGED` receiver |
| No leaked observers/receivers/Activity refs | observer removed; receiver on `applicationContext` and unregistered; callback holds no Activity beyond the effect |
| Unsupported vs Disabled preserved | `NfcCapability.classify` unchanged; UI branches unchanged |
| Composition disposal as extra cleanup | `onDispose` performs the same teardown |

---

## 3. F-3 — NDEF exception handling

### 3.1 Shape

Tag reading moved behind a **pure boundary** so the exception behaviour is unit-testable:

```kotlin
object NfcTagDescription {
    fun describe(read: () -> List<RawRecord>?): String
}
```

- `read()` returns `null` for "no NDEF technology", an empty list for "no readable message", or the
  records. **It may throw.**
- `describe` catches `IOException` **and** `RuntimeException` (the unchecked failures `Ndef`/`Tag`
  can raise) and returns `"This tag couldn't be read."`.
- Android side: `describeTag(tag)` is a three-line adapter (`Ndef.get` → `cachedNdefMessage` → map);
  the `IOException` it can throw propagates into `describe`'s handler.

### 3.2 Requirements mapping

| Requirement | Implementation |
| --- | --- |
| Handle `IOException` and runtime exceptions | explicit `catch (IOException)` + `catch (RuntimeException)` |
| Unreadable tag never crashes | no exception escapes into the reader callback |
| Unreadable is never reported as a Flint tag | distinct `UNREADABLE` constant, asserted by test |
| No routine executed or resolved | the boundary returns a string only; no store/engine reference exists in the module |

### 3.3 Message set (all distinct, all non-executing)

`UNREADABLE` · `NO_NDEF` · `NO_MESSAGE` · `FOREIGN` · `RECOGNISED` (`"Flint tag recognised. Nothing runs yet."`) · `"Not a Flint tag: <reason>."`

---

## 4. Test results (executed)

| Suite | Tests | Result |
| --- | --- | --- |
| `NfcCapabilityTest` | 5 | ✅ |
| `NfcReaderLifecycleTest` | **18** (was 11) | ✅ |
| `NfcPayloadTest` | 10 | ✅ |
| **`NfcTagDescriptionTest`** | **11** (new) | ✅ |
| **Total** | **44** | **0 failures** |

New lifecycle cases: repeated resume enables once · repeated pause disables once · ON_PAUSE +
ON_DESTROY + dispose issues no further disable · disposal without pause disables exactly once ·
NFC off→on disables then re-enables · repeated NFC-off notifications issue nothing · late callback
after an NFC-off transition is ignored.

New description cases: valid record recognised · `IOException` → unreadable · `RuntimeException` →
unreadable · no NDEF → distinct message · empty records → no readable message · foreign MIME →
not a Flint tag · malformed payload → not recognised · corrupted payload → not recognised · null
payload → no readable message · our record found when not first · all five outcomes distinct.

### Build

| Check | Result |
| --- | --- |
| `:core:core-nfc:test` | **BUILD SUCCESSFUL** |
| `:feature:feature-nfc:compileDebugKotlin` | **BUILD SUCCESSFUL** |
| `:app:assembleDebug` | **BUILD SUCCESSFUL** (17 MB APK) |

---

## 5. Lifecycle edge-case results

| Edge case | How verified | Result |
| --- | --- | --- |
| Repeated `ON_RESUME` | unit test | ✅ one enable |
| Repeated `ON_PAUSE` | unit test | ✅ one disable |
| `ON_PAUSE` + `ON_DESTROY` + dispose | unit test | ✅ no extra commands |
| Late callback after stop | unit test | ✅ ignored |
| NFC off→on while visible | unit test (state machine) + receiver wiring | ✅ disable then enable |
| Repeated NFC-off notifications | unit test | ✅ no extra commands |
| **Background/foreground on a device** | emulator: Home → return | ✅ process alive (pid 4136), screen re-rendered, **no crash, no exceptions in logcat** |
| Returning from NFC settings | not verifiable here (emulator has no NFC to enable) | ⛔ physical |
| Reader actually starts/stops | not verifiable here (no adapter) | ⛔ physical |

---

## 6. Emulator re-validation (no-NFC branch)

Cold boot → install → open Settings → **NFC tags**:

```
FOREGROUND SCANNING
NFC tags
This device doesn't have NFC hardware.
NFC tags are unavailable here. Nothing else in Flint is affected.
Done
```

After Home → return: the same screen, process alive, `logcat -b crash` **empty**, no
`FATAL EXCEPTION`, no `AndroidRuntime` entries for `com.flint.peakfocus`.

---

## 7. Remaining physical-device blockers

| # | Blocker |
| --- | --- |
| P-1 | **Reader enable/disable cannot be exercised** — the emulator has no NFC service, so `enableReaderMode` never runs |
| P-2 | Returning from system NFC settings with NFC actually turned on |
| P-3 | `ACTION_ADAPTER_STATE_CHANGED` with a real toggle (Quick Settings) |
| P-4 | `Disabled` state copy on a real device |
| P-5 | Real tag read → `IOException` path on a worn/foreign tag |
| P-6 | OEM broadcast/state behaviour |

---

## 8. Git integrity

| Check | Result |
| --- | --- |
| Worktree | `feat/nfc-phase1-s2` @ `491afca` |
| Original tree | **49 porcelain / 9 staged / 16 unstaged — unchanged** |
| Engine/arbiter/blocking/streaks/history | **unchanged** |
| `ios-app` | **CLEAN** |
| Commits / pushes / resets / cleans / stashes | **none** |
| S3 / iOS | **not started** |

---

## 9. Non-claims

- Reader mode has never been enabled on any real device.
- No tag has been read.
- The emulator run proves the no-NFC branch and crash-free lifecycle only.
