# S1 — Android NFC foundation: implementation report

**Status:** implemented in the isolated worktree; compiled, unit-tested and emulator-verified.
**Not** verified on physical NFC hardware. No session execution exists.

---

## 1. What S1 delivered

| # | Requirement | Where |
| --- | --- | --- |
| 1 | NFC capability detection | `NfcCapability.classify(...)` (`:core:core-nfc`) |
| 2 | Graceful handling of devices without NFC | `NfcAvailability.Unsupported` + honest screen state |
| 3 | Adapter availability and enabled-state checks | both signals required; `Disabled` is a distinct state |
| 4 | Foreground reader-mode lifecycle | `NfcReaderLifecycle` (pure state machine) + binding |
| 5 | Safe Activity lifecycle transitions | enable on screen-enter, **disable on dispose**; no duplicate enable |
| 6 | Minimal scanning entry point + honest unavailable states | Settings → "NFC tags" → `NfcScanScreen` |
| 7 | Unit tests | 26 JVM tests in `:core:core-nfc` |

Out of scope and **not** present: registry, tag→rule resolution, session start, UID as credential,
live-selection fallback, background scanning, any exported NFC component.

---

## 2. Exact files changed

### 2.1 New modules

```
android-app/core/core-nfc/
├── build.gradle.kts                                    pure-Kotlin JVM module (no Android deps)
└── src/
    ├── main/kotlin/com/flint/peakfocus/core/nfc/
    │   ├── NfcAvailability.kt                           Available | Disabled | Unsupported
    │   ├── NfcCapability.kt                             pure classification
    │   ├── NfcReaderLifecycle.kt                        state machine + commands
    │   └── NfcPayload.kt                                approved 19-byte contract (v1 + CRC-8/ATM)
    └── test/kotlin/com/flint/peakfocus/core/nfc/
        ├── NfcCapabilityTest.kt                         5 tests
        ├── NfcReaderLifecycleTest.kt                   11 tests
        └── NfcPayloadTest.kt                           10 tests

android-app/feature/feature-nfc/
├── build.gradle.kts                                    android-library + Compose
└── src/main/kotlin/com/flint/peakfocus/feature/nfc/
    └── NfcScanScreen.kt                                Compose surface + NfcAdapter binding
```

### 2.2 Modified files (5)

| File | Change |
| --- | --- |
| `android-app/settings.gradle.kts` | `include(":core:core-nfc")`, `include(":feature:feature-nfc")` |
| `android-app/app/build.gradle.kts` | `implementation(project(":feature:feature-nfc"))` |
| `android-app/app/src/main/AndroidManifest.xml` | `<uses-permission android:name="android.permission.NFC"/>` and `<uses-feature android:name="android.hardware.nfc" android:required="false"/>`. **No NFC intent filter.** |
| `android-app/app/src/main/kotlin/com/flint/peakfocus/MainActivity.kt` | `Detail.Nfc`, one import, `onNfc` wiring on `SettingsScreen`, one `when` branch rendering `NfcScanScreen` |
| `android-app/feature/feature-settings/.../SettingsScreen.kt` | optional `onNfc` parameter + a "NFC tags" row (same pattern as the existing debug-only `onAccount` row) |

**Not touched:** any blocking module, the decision engine, the rules arbiter, `TimerViewModel`,
`TimerScreen`, core-history, or any streaks-related file.

---

## 3. Architecture and lifecycle

### 3.1 Why a pure state machine

The Android binding is untestable without a device; the *decisions* are not. So:

```
Activity/screen events ──► NfcReaderLifecycle (pure) ──► [EnableReaderMode | DisableReaderMode]
                                        │
                                        └──► feature-nfc applies them to NfcAdapter
```

`NfcReaderLifecycle` holds a single `IDLE | SCANNING` state and enforces:

- **Never enable twice** without an intervening pause.
- **Never leave the reader enabled** after the screen leaves composition.
- **Never enable** when availability is `Disabled` or `Unsupported`.
- **Ignore late tag callbacks** that arrive while not scanning (`onTagReceived()`).
- **Disable immediately** if NFC is switched off mid-scan (`onAvailabilityChanged`).

### 3.2 Capability rules

| Feature | Adapter | Enabled | State | User copy |
| --- | --- | --- | --- | --- |
| ✗ | any | any | `Unsupported` | "This device doesn't have NFC hardware." — no retry affordance |
| ✓ | ✗ | any | `Unsupported` | same (signals disagree → treat as absent) |
| ✓ | ✓ | ✗ | `Disabled` | "NFC is turned off." + Open NFC settings |
| ✓ | ✓ | ✓ | `Available` | reader mode enabled |

`Disabled` and `Unsupported` are deliberately kept apart: one is fixable in Settings, the other
never will be.

### 3.3 Reader mode specifics

- `FLAG_READER_NFC_A` only — NTAG215 is ISO 14443-A.
- No `FLAG_READER_SKIP_NDEF_CHECK`, so the OS delivers the cached NDEF message we parse.
- `NfcAdapter.ignore()` is **API 24** and is therefore **not used** (minSdk 23).
- No exported component and no intent filter: reader mode binds a live callback, so the
  forged-intent / MIME-competition surface stays at zero.
- The reader is enabled when the screen enters composition and disabled in `onDispose`.

### 3.4 What the screen does with a tag

1. `Ndef.get(tag)` → `cachedNdefMessage`; if absent, an honest message.
2. Take the **first record whose MIME type is `application/x-flint-nfc`**; anything else →
   "Not a Flint tag (different record type)". **No URI is ever opened.**
3. `NfcPayload.decode(payload)` → version → token length → CRC.
4. Show "Flint tag recognised. Nothing runs yet." or "Not a Flint tag: <reason>".

The token is **never displayed**, and nothing is resolved or executed. UID is not read at all.

---

## 4. Build and test results (real, executed)

| Check | Command | Result |
| --- | --- | --- |
| Foundation unit tests | `gradlew :core:core-nfc:test --offline` | **BUILD SUCCESSFUL — 26 tests, 0 failures** |
| Feature module compiles | `gradlew :feature:feature-nfc:compileDebugKotlin --offline` | **BUILD SUCCESSFUL** |
| App builds | `gradlew :app:assembleDebug --offline` | **BUILD SUCCESSFUL** (17 MB debug APK) |

Test breakdown:

| Suite | Tests |
| --- | --- |
| `NfcCapabilityTest` | 5 |
| `NfcReaderLifecycleTest` | 11 |
| `NfcPayloadTest` | 10 |

Payload tests include the shared cross-platform vector
(`01000102030405060708090a0b0c0d0e0f00ea`), the CRC-8/ATM known answer (`0xF4`), all 152 single-bit
corruptions rejected, version rejection, all-zero token rejection, and flag tolerance.

> **Toolchain note:** the whole build ran **offline on JDK 17** with the Gradle wrapper 9.8.2 and
> AGP 9.5.0. JDK 21 was **not** required for this work.

---

## 5. Emulator results (device: `sdk_gphone64_x86_64`, Android 16 / API 36, no NFC)

### 5.1 Platform facts

| Check | Observed |
| --- | --- |
| `pm list features` for `android.hardware.nfc` | **absent** |
| `dumpsys nfc` | **`Can't find service: nfc`** |
| `NfcAdapter.getDefaultAdapter` | returns null (no service/adapter) |
| App launched | `mCurrentFocus=…/com.flint.peakfocus.MainActivity` |
| Process alive after opening the NFC screen | **yes (`pidof` → 2823)** — no crash |

### 5.2 UI walk (real device hierarchy dumps)

Settings ("You") screen contains the new entry point:

```
KEEP BLOCKING ALIVE
You
Connected sandbox (debug)
NFC tags            ← new row
```

After tapping **NFC tags**, the hierarchy contains exactly:

```
FOREGROUND SCANNING
NFC tags
This device doesn't have NFC hardware.
NFC tags are unavailable here. Nothing else in Flint is affected.
Done
```

### 5.3 What this proves and does not prove

**Proves:** the capability gate classifies correctly on a no-NFC target; the entry point is
reachable; the unavailable state is honest; **the app does not crash** on the no-NFC path.

**Does not prove:** that scanning works. No tag was ever read. Reader mode was never exercised —
the emulator has no NFC service, and there is no tag-injection mechanism.

---

## 6. Remaining physical-device blockers

| # | Blocker | Consequence |
| --- | --- | --- |
| P-1 | **No physical Android phone with NFC** | `enableReaderMode` callback, NDEF delivery and the "recognised"/"not a Flint tag" copy are unverified |
| P-2 | **Stickers never read** (`GET_VERSION` outstanding) | chip identity still datasheet-derived |
| P-3 | `Disabled` state unverified | requires a device where NFC can be toggled |
| P-4 | Lifecycle under real backgrounding | emulator can only show the no-NFC branch |
| P-5 | API 23–25 behaviour | no such device available |

**Do not describe NFC scanning as working until P-1 is completed.**

---

## 7. Git integrity

| Check | Result |
| --- | --- |
| Worktree branch / HEAD | `feat/nfc-phase1-s2` / `491afca` |
| Original tree | untouched — 49 porcelain lines, 9 staged, 16 unstaged (identical to session start) |
| Files changed | the 5 modifications + 2 new modules listed in §2 |
| Commits / pushes | **none** |
| iOS files, entitlements, Xcode, signing | **untouched** |
| S3 / S4 / S5 / S6 / S7 | **not started** |

---

## 8. Deliberate non-claims

- NFC scanning is **not** claimed to work.
- No tag was read, written, or identified.
- No rule was resolved and no session was started.
- The emulator result is **not** physical-device validation.
