# EV-1 — Android emulator validation

**Status:** complete for everything an emulator can prove. **No physical NFC validation.**
**No production NFC code was changed.**

---

## 1. Files changed

| File | Change | Variant |
| --- | --- | --- |
| `android-app/app/src/debug/kotlin/com/flint/peakfocus/debug/NfcSimulatorActivity.kt` | **new** — debug-only pipeline driver | **debug only** |
| `android-app/app/src/debug/AndroidManifest.xml` | registers that activity | **debug only** |

**Zero files under `src/main` were modified.** The rules engine, arbiter, protection policy, blocking
modules, streaks, history, the S2 contract, the reader lifecycle, and iOS are untouched.

---

## 2. Testability finding (checked before adding anything)

The pipeline was already injectable — no parallel implementation was needed:

```kotlin
NfcTriggerCoordinator(
    registry: NfcTagRegistry,          // real: DataStoreNfcTagStore(nfc_tags_v1)
    groups: suspend () -> List<AppGroup>,
    session: NfcSessionStartPort,      // real: NfcSessionStarter (commitTimer)
)
suspend fun onTagPayload(payload: ByteArray?): NfcTriggerOutcome
```

The only missing piece was a way to *drive* it on a device. The debug activity therefore does
**one** thing: feed synthetic 19-byte payloads into that constructor and render
`outcome.message()`. It cannot bypass decoding, registry lookup, target resolution, debounce, or the
commitment gate, because it calls the same object the production screen calls.

**No instrumentation/UI test was added or run.** All automation on the emulator was driven through
`adb` (uiautomator dumps + taps). This is stated explicitly so it is not mistaken for an
`androidTest` suite.

---

## 3. Scenarios and results

### 3.1 Executed on the emulator, through production components (**SIMULATED payloads**)

Raw log captured from the running app (`uiautomator` text dump):

```
valid registered (repeat #2) -> This tap was already handled.
valid registered (repeat #1) -> This tap was already handled.
valid registered             -> Protection service is not connected. Retry or check setup.
domain-only                  -> This tag's selection has no apps.
empty group                  -> This tag's selection has no apps.
disabled                     -> This tag is turned off. Enable it in NFC tags.
unknown token                -> This sticker isn't registered on this device.
short payload                -> Not a Flint tag.
zero token                   -> Not a Flint tag.
version 2                    -> Not a Flint tag.
bad CRC                      -> Not a Flint tag.
```

| Scenario | Result | Meaning |
| --- | --- | --- |
| Valid S2 payload, registered & enabled | reached the **real** `commitTimer` gate → refused ("Protection service is not connected") | parsing, registry, resolution all pass; **safety still refuses** — no session started |
| Repeat within 2 s (×2) | `This tap was already handled.` | debounce works, and it precedes session checks |
| Unknown token | `This sticker isn't registered…` | no execution |
| Disabled registration | `This tag is turned off…` | no execution |
| Empty selection | `This tag's selection has no apps.` | refused before the engine |
| **Domain-only selection** | `This tag's selection has no apps.` | **AUD-3 fix confirmed on device** |
| Bad CRC | `Not a Flint tag.` | rejected |
| Version 2 | `Not a Flint tag.` | rejected, not reinterpreted |
| Zero token | `Not a Flint tag.` | rejected |
| 4-byte payload | `Not a Flint tag.` | rejected |

### 3.2 Management UI (real screen, real DataStore, on the emulator)

After seeding through the same registry, Settings → **NFC tags** rendered:

```
STICKERS & SELECTIONS · NFC tags
This device doesn't have NFC hardware.
Sim registered      / Sim apps
Sim deleted         / Missing selection
Sim disabled
Sim empty group     / Sim empty
Sim sites only      / Sim sites
Change selection · Remove · Reset NFC tags · Done
```

| Capability | Verified |
| --- | --- |
| List registrations with alias + resolved selection name | ✅ |
| Deleted target shown honestly ("Missing selection") | ✅ |
| Reassign / enable-disable / remove controls present | ✅ (controls rendered) |
| Confirmed reset | ✅ dialog text captured, then `NFC tags reset.` + `No tags registered yet.` |
| Corrupt-storage preservation | unit-tested (`NfcTagStoreTest`), not reproducible through the UI on this build |

Reset dialog copy, verbatim:

```
Reset NFC tags?
This removes every NFC tag registration on this device.
Your rules, selections and focus history are not affected.
Cancel · Reset
```

After confirming: `NFC tags reset.` / `No tags registered yet.` — process alive (pid 2195),
**crash buffer clean**.

### 3.3 Unit tests executed (not emulator evidence)

| Suite | Result |
| --- | --- |
| `:core:core-nfc:test` | **83 tests, 0 failures** |
| `NfcTagStoreTest` (reset scoping + concurrency) | **4 tests, 0 failures** |

These cover what the emulator cannot reach: ambiguous targets, concurrent starts against the real
commitment store, `CancellationException` propagation, commitment exceptions, and corrupt-registry
handling.

---

## 4. Emulator evidence summary

| Check | Result |
| --- | --- |
| `FEATURE_NFC` / adapter / `nfc` service | absent (unchanged) |
| Debug APK install + launch | **Success** |
| Simulator activity focused | `mCurrentFocus=…debug.NfcSimulatorActivity` |
| Management screen renders seeded records | ✅ |
| Reset dialog + confirm + empty state | ✅ |
| Crash buffer after all scenarios | **clean** |
| Process alive at the end | pid 2195 |

---

## 5. Release-build exclusion proof (APK level)

| APK | Size | contains `NfcSimulatorActivity` |
| --- | --- | --- |
| `app-debug.apk` | 18.9 MB | **true** (positive control) |
| `app-release.apk` | 3.2 MB | **false** |

Method: opened each APK, read every `classes*.dex`, searched raw bytes for the class name. The
release APK also contains `NfcTagsScreen` (so the search is not a false negative), while the debug
APK contains the simulator — proving the debug source set is the only thing that carries it.

`app/src/debug` is compiled only for the debug variant; release never sees it.

**Caveat:** `assembleRelease` could not run with lint in this offline environment —
`androidx.annotation:annotation-experimental:1.4.0.aar` is not in the Gradle cache. The APK above was
produced with `-x lintVitalAnalyzeRelease -x lintVitalRelease`. That is an environment limitation,
not a code issue, and it means **release lint has not been run** for this change.

---

## 6. Defects and observations

| ID | Severity | Finding |
| --- | --- | --- |
| **EV-1** | Info | A valid registered tag is refused with *"Protection service is not connected. Retry or check setup."* on the emulator. That is the **intended** safety gate (no accessibility/usage detector), and it proves NFC cannot start a session when prerequisites are unmet. Not a defect |
| **EV-2** | Info | Duplicate app-group ids **cannot** be created through `GroupsStore.upsert` (replace-by-id), so `NOOP_AMBIGUOUS_TARGET` is reachable only from corrupt/hand-edited storage. Ambiguity remains unit-tested only |
| **EV-3** | Low (environment) | Release lint cannot resolve its classpath offline; `assembleRelease` requires excluding lint tasks |
| **EV-4** | Low | `NfcTriggerCoordinator` was not found by the string scan in the release dex (likely R8 inlining/renaming); `NfcTagsScreen` was found. The simulator's **absence** is what the proof relies on, supported by the debug-APK positive control |

No production defect was discovered that requires expanding scope.

---

## 7. Separation of evidence

1. **Unit tests executed** — 83 (core-nfc) + 4 (NfcTagStoreTest). Pure JVM.
2. **Instrumentation/UI tests executed** — **none**. No `androidTest` was added; the UI was driven
   via `adb`.
3. **Emulator manual checks executed** — simulator pipeline log, management list, reset dialog,
   crash-buffer check.
4. **Simulated scenarios** — every payload above is synthetic. **They are not NFC hardware reads.**
5. **Physical hardware tests** — **not performed.**

---

## 8. Physical tests still outstanding

| # | Test |
| --- | --- |
| P-1 | Real NTAG215 tap → validated token in the production screen |
| P-2 | Real registered sticker → session actually starts and blocks apps |
| P-3 | Harder-wait behaviour on a real clock |
| P-4 | Background / locked no-op |
| P-5 | OEM variance (Samsung / Xiaomi / Oppo) |
| P-6 | `Disabled` NFC copy on a device |
| P-7 | Registry survival across reinstall |
| P-8 | Reader-mode enable/disable on real hardware |

---

## 9. Git integrity

| Check | Result |
| --- | --- |
| Worktree | `feat/nfc-phase1-s2` @ `491afca`, **0 commits ahead** |
| Original checkout | `feat/streaks-experience`, **49 porcelain / 9 staged / 16 unstaged — unchanged** |
| Production `src/main` files | **0 changed by EV-1** |
| Rules engine / arbiter / protection / blocking / streaks / history / iOS | **untouched** |
| Commits / pushes / resets / cleans / stashes / amendments | **none** |
