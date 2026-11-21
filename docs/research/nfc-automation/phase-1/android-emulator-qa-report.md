# Android emulator QA report — NFC Phase 1

Independent, human-style validation of the running application. **No production code was modified.**
Emulator payloads are synthetic: nothing in this report is physical NFC evidence.

---

## 1. Environment and emulator

| Item | Value |
|---|---|
| Host | Windows 11 26200, AMD64, WHPX acceleration available |
| Emulator | `emulator-5554`, AVD `flint-windows-local` |
| Image | `sdk_gphone64_x86_64`, **Android 16 (SDK 36)**, x86_64 |
| Image tag | `google_apis_playstore` (Play Store image) |
| RAM / data | 2 GB / 6 GB |
| **NFC hardware** | **`FEATURE_NFC = false`, no `nfc` system service.** The image cannot read a tag. |
| Graphics | `swiftshader_indirect` (software rendering) |
| Emulator boot | **41.4 s** to `Boot completed` (cold boot, `-no-snapshot`) |
| App cold start | **13.5 s**, then **17.4 s** (`am start -W` returned `Status: timeout`, WaitTime 17 352 ms) |
| Guest load | 10–15 during validation (software GPU + a concurrent Gradle run) |

The AVD lives on `D:` (5.04 GB); `C:` had ~0.15 GB free throughout, so Gradle's project cache was kept
on `D:` and no source tree was touched.

## 2. Git integrity

| Item | Value |
|---|---|
| Branch / HEAD | `feat/nfc-phase1-s2` / `491afca`, **0 commits ahead** |
| Worktree | uncommitted/untracked as before the run; file hashes of all NFC sources unchanged |
| Primary checkout | `flint-app` @ `feat/streaks-experience`, `49` porcelain / `9` staged / `16` unstaged — untouched |
| Artifacts added | `.qa-evidence/` (screenshots + UI dumps), untracked; safe to delete |

No reset, clean, stash, rebase, checkout, commit or push was performed.

## 3. Build and installation

| Step | Result |
|---|---|
| `:app:assembleDebug` | APK present, 17.1 MB |
| `adb install -r app-debug.apk` | **Success** |
| Package | `com.flint.peakfocus` (applicationId and namespace agree) |
| Launch | `Status: ok`, COLD, no fatal exception, no missing dependency |
| Foreground | `topResumedActivity=com.flint.peakfocus/.MainActivity` |

## 4. UI walkthrough (live device, accessibility hierarchy)

| Screen | Observation | Result |
|---|---|---|
| Today | Date, blocking health ("Blocking is on (backup path)"), 0m focused, templates, Start focus, 4 tabs | PASSED |
| You (settings) | "NFC tags" row present; "Connected sandbox (debug)" row present (**debug build only**, expected) | PASSED |
| NFC tags (no hardware) | "This device doesn't have NFC hardware."; **Scan a tag and Program a new sticker both `enabled=false`** | PASSED |
| Empty state | "No tags registered yet." | PASSED |
| Tag list (5 seeded) | Alias + group name per row; deleted target renders **"Missing selection"** | PASSED |
| Edit form | "Edit tag", truncated sticker prefix (`01020304…`), Name field, Selection, Duration, Break level, Save/Cancel | PASSED |
| Alias edit | Renamed to `QA_alias`; "Tag updated."; list refreshed | PASSED |
| Reassignment | Picker lists exactly the 3 saved groups; selecting "Sim empty" → "Selection changed." | PASSED |
| Enable/disable | Switch toggled and persisted | PASSED |
| Remove | Row removed; token no longer resolves | PASSED |
| Reset | Dialog names the scope ("rules, selections and focus history are not affected"); "NFC tags reset."; list empty | PASSED |
| Navigation / Back | Overlay screens return correctly; Back from the NFC screen leaves the app as expected | PASSED |

**Caveat:** this environment cannot render PNGs to the agent, so screenshots are captured as artefacts
for human review but **layout/pixel judgements are not claimed**. Structural checks used node bounds
against the 1080 × 2400 viewport; no control exceeded the viewport.

**Observed text anomaly (LOW, unconfirmed):** special characters appear mangled in the UI dump —
e.g. `Weekdays A� 09:00�?"12:00`, `TUESDAY A� 17 NOVEMBER`. This is the same pattern as a known
mojibake artefact in this repo's dumps. It may be dump-encoding only; **a human must confirm from the
screenshots** before it is called a product defect.

## 5. Debug simulator matrix (real coordinator, synthetic payloads)

The simulator is not a mock: it builds the production `FlintPreferences.nfcTags` registry, the
production `NfcTriggerCoordinator`, and the production `NfcSessionStarter` (`commitTimer`)
(`NfcSimulatorActivity.kt:80-87`).

| # | Case | Observed | Correct? |
|---|---|---|---|
| 1 | Valid registered token | **`Started "Sim registered".`** — a real session started | PASSED |
| 2 | Unknown token | "This sticker isn't registered on this device." | PASSED |
| 3 | Wrong length (4 bytes) | "Not a Flint tag." | PASSED |
| 4 | Bad CRC | "Not a Flint tag." | PASSED |
| 5 | Version 2 | "Not a Flint tag." | PASSED |
| 6 | All-zero token | "Not a Flint tag." | PASSED |
| 7 | Disabled tag | "This tag is turned off. Enable it in NFC tags." | PASSED |
| 8 | Removed tag (after Remove) | "This sticker isn't registered on this device." | PASSED |
| 9 | Deleted target | Surfaced in the list as **"Missing selection"**; no fallback (no trigger button for this token) | PASSED (UI) / not triggered |
| 10 | Empty group | "This tag's selection has no apps." | PASSED |
| 11 | Domain-only group | "This tag's selection has no apps." | PASSED |
| 12 | Rapid repeat while a session runs | 1st: "A Timer is already active. Finish it before starting another." 2nd: "This tap was already handled." | PASSED (engine refusal + debounce) |
| 13 | Reassignment | Same token after reassigning to the empty group → "This tag's selection has no apps." | PASSED |
| 14 | Corrupt persisted data | **NOT RUN** — see §11 | — |
| 15 | Restart persistence | All registrations and mutations survived two cold restarts | PASSED |
| 16 | Trigger while a session is active | Engine refusal, existing session untouched | PASSED |

**No case started a session for invalid, disabled, missing, empty or removed registrations. No case
fell back to another group.** The only successful start used the registration's own group, duration
(30 min) and break level, and the resulting session appeared on Today as **`SIM REGISTERED`**.

## 6. Reader ownership and lifecycle

| Case | Result |
|---|---|
| App foreground → background (HOME) → foreground | No crash, no ANR, process alive, activity restored |
| NFC-related runtime errors | **none** (`NfcAdapter` is null, so reader binding is skipped by design) |
| Reader enable/disable, ownership hand-off, adapter toggles | **NOT OBSERVABLE** — the image has no NFC service, so no reader is ever enabled |

F-02 (management screen open but idle → no reader owner) is unchanged and is recorded as an accepted
limitation; it was not "fixed".

## 7. Persistence

Two cold restarts (`am force-stop` → relaunch) preserved: alias (`QA_alias`), reassignment
(`Sim empty`), enable state (previously disabled tag now on), and removal (`Sim sites only` gone).
Stored state lives in the app's `flint_preferences` DataStore (the NFC key is a value inside it, not a
separate file). Reset removed only NFC registrations.

## 8. Regression tests (exact results)

| Task | Result |
|---|---|
| `:core:core-nfc:test` | **117 passed, 0 failed** |
| `:feature:feature-nfc:test` | 0 tests — **the module has no test sources**; NFC coverage lives in `:core:core-nfc` |
| `:feature:feature-blocklist:test` (debug) | 269 run, **1 failed** — E-2 |
| `:feature:feature-blocklist:test` (release) | 241 run, **1 failed** — E-2 |

E-2 (`AppDetailCopyTest > times show the weekday only when not today`, JDK 17 CLDR space vs U+202F) is
the known environment failure; E-1 (3 DataStore file-lock tests) remains as documented. Neither was
touched or suppressed.

## 9. Release artifact inspection (the APK actually built here)

| Check | Result |
|---|---|
| `app-release.apk` | 3.2 MB, R8-minified |
| `android.permission.NFC` | present |
| `android.hardware.nfc` | declared **not required** |
| NFC intent filters | **none** (no `NFC_*` action anywhere in the built manifest) |
| `NfcSimulatorActivity` | **absent** — not in the manifest, not in the dex |
| `GlanceFixtureActivity` | absent |
| `"NFC simulator (debug only)"`, `"Simulated tag"` | **absent** from the dex |
| `application/x-flint-nfc` | present |
| `"This device doesn't have NFC hardware."` | present (production NFC screen string) |

## 10. Physical-device tests still pending

All 44 rows of `android-ntag215-checklist.md`, including: programming a blank NTAG215, read-back
verification, `UnverifiedWrite` vs `Programmed`, interrupted write, read-only and occupied tags,
real tap → session, reader enable/disable, background and locked-device behaviour, Activity
recreation, and cross-device exchange with iOS. **None has been run.**

## 11. Confirmed defects and findings

### D-1 — ANR on cold start under load (MEDIUM, environment-suspect)

- **Evidence:** `ANR in com.flint.peakfocus (com.flint.peakfocus/.MainActivity)`,
  `Reason: Input dispatching timed out (… Waited 5001ms for FocusEvent(hasFocus=true))`,
  `Load: 11.42 / 15.82 / 11.43`. Three ANR records exist in dropbox for this package.
- **Reproduction:** launch the app and tap within the first few seconds while the host is busy
  (Gradle `--rerun-tasks` running). Cold start measured 13.5 s, then 17.4 s.
- **Not reproduced** on retry after load subsided: no ANR, and the app used **0.0 % CPU** idle with
  114 MB PSS.
- **Assessment:** input racing a very slow software-rendered startup, not a spinning process. Still a
  real user-visible risk on slow devices. **Needs re-test on hardware** before any code change.
- **Blocks submission:** no. **Blocks a claim of "responsive on low-end devices":** yes.

### D-2 — stale NFC list when returned to without recomposition (LOW)

- **Evidence:** after the simulator seeded 5 tags, pressing Back to the already-composed NFC screen
  still showed "No tags registered yet." until the screen was re-entered.
- **Cause:** `LaunchedEffect(Unit) { reload() }` runs once per composition.
- **Impact:** cosmetic only in production — the registry cannot change from outside the screen except
  in debug. Worth a lifecycle-aware refresh if the screen ever becomes long-lived.

### D-3 — corrupt-store path not exercised on-device (INFORMATIONAL)

The NFC registry is a value inside the shared `flint_preferences` DataStore. Corrupting the file
would trigger DataStore's own corruption handler **before** `NfcRegistrationCodec`, and would take
unrelated preferences with it — so the on-device test would prove nothing while risking user data.
The codec/store fail-closed behaviour is covered by unit tests instead. **NOT RUN, deliberately.**

### D-4 — emulator exposes no NFC (INFORMATIONAL)

`FEATURE_NFC=false`, no `nfc` service. Everything the NFC hardware would exercise — reader mode,
tag discovery, NDEF write — is impossible here. This is the reason the verdict cannot be higher.

## 12. Accepted limitations (unchanged)

- **F-02:** with the NFC screen open and idle, no reader owner is active, so a tap does nothing there.
- **iOS does not program tags** in Phase 1 (Android-only writer).
- **D-07 metadata cleanup** remains deferred and unwired.
- Debug-only rows (`Connected sandbox (debug)`) and simulator-seeded groups (`Sim apps`, `Sim empty`,
  `Sim sites`) are test artefacts present only in debug builds / this device.

## 13. Verdict

**`ANDROID SOFTWARE VALIDATION PASSED WITH LIMITATIONS`**

### Direct answers

- **Is the Android application functioning correctly inside the emulator?** **Yes.** It installs,
  launches, navigates, persists across restarts, and the NFC management surface behaves honestly on a
  device without NFC hardware (unavailable state, actions disabled, empty state, scoped reset).
- **Is the NFC software pipeline verified?** **Yes, with synthetic payloads.** Decode → registry →
  enabled → target resolution → safety/commitment → session start was exercised end-to-end, and every
  refusal path behaved correctly. Reader-mode delivery is **not** verified (no NFC service).
- **Is the Android tag writer verified?** **No.** `NfcProvisioning` is unit-tested and `NfcTagWriter`
  is inspection-reviewed, but no NDEF write or read-back has ever executed. The "Program a new
  sticker" button is disabled on this image.
- **Is Android ready for physical NFC testing?** **Yes.** Everything that can be proven without a
  radio is green; the remaining risk is exactly the hardware path the checklist targets.
- **What remains before Android Phase 1 is fully verified?** A real NFC phone and NTAG215 covering
  all 44 rows — programming, read-back, interrupted write, refusal cases, lifecycle, locked-device,
  restart and cross-device exchange — plus a re-test of D-1 on real hardware.
