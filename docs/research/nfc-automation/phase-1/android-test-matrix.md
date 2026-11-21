# Android NFC — consolidated test matrix

One table per area. Statuses are exactly **PASS**, **FAIL**, **BLOCKED**, **NOT TESTED**.

- **PASS** — executed and observed correct.
- **FAIL** — executed and observed wrong (each has a finding ID).
- **BLOCKED** — cannot execute in the available environment (detail in the row).
- **NOT TESTED** — executable in principle, not yet attempted.

Environment for every PASS below: `emulator-5554`, Android 16 / SDK 36, `sdk_gphone64_x86_64`,
**`FEATURE_NFC=false`**, payloads synthetic. Evidence: `android-emulator-qa-report.md` and
`.qa-evidence/INDEX.md`.

---

## A. Build, install, artefact

| ID | Item | Status | Evidence |
|---|---|---|---|
| A1 | Debug build | **PASS** | `:app:assembleDebug`, 17.1 MB |
| A2 | Install on device | **PASS** | `adb install -r` → Success |
| A3 | Launch, no fatal exception | **PASS** | `Status: ok`, no `FATAL EXCEPTION` |
| A4 | Release build | **PASS** | 3.2 MB, R8 |
| A5 | Release: NFC permission present | **PASS** | `aapt2 dump xmltree` |
| A6 | Release: `hardware.nfc` not required | **PASS** | `aapt2 dump badging` → `uses-feature-not-required` |
| A7 | Release: no NFC intent filters | **PASS** | no `NFC_*` action in built manifest |
| A8 | Release: simulator absent | **PASS** | `NfcSimulatorActivity` absent from manifest **and** dex; simulator strings absent |
| A9 | Release: payload MIME present | **PASS** | `application/x-flint-nfc` in dex |
| A10 | `feature-nfc` has unit tests | **FAIL (coverage gap)** | module has **0 test sources**; NFC tests live in `:core:core-nfc` |

## B. Automated tests

| ID | Item | Status | Evidence |
|---|---|---|---|
| B1 | `:core:core-nfc:test` | **PASS** | **117 tests, 0 failures** |
| B2 | `:feature:feature-blocklist:test` (debug) | **FAIL (E-2)** | 269 run, 1 failed — `AppDetailCopyTest` JDK CLDR |
| B3 | `:feature:feature-blocklist:test` (release) | **FAIL (E-2)** | 241 run, 1 failed — same test |
| B4 | `:core:core-datastore:test` | **FAIL (E-1)** | 344 run, 3 failed — DataStore file locks; pre-existing at `491afca` |
| B5 | `:app:testOfflineLegalGenerator` | **FAIL (known)** | 4 fixture failures, documented at baseline |
| B6 | Swift contract suite (27) | **BLOCKED** | no macOS/Swift on this host |

## C. NFC software pipeline (emulator, synthetic payloads, real coordinator)

| ID | Item | Status | Evidence |
|---|---|---|---|
| C1 | Valid registered token starts a session | **PASS** | `Started "Sim registered."`; session visible as `SIM REGISTERED` |
| C2 | Unknown token refused | **PASS** | "This sticker isn't registered on this device." |
| C3 | Wrong length refused | **PASS** | "Not a Flint tag." |
| C4 | Bad CRC refused | **PASS** | "Not a Flint tag." |
| C5 | Unsupported version refused | **PASS** | "Not a Flint tag." |
| C6 | All-zero token refused | **PASS** | "Not a Flint tag." |
| C7 | Disabled tag never triggers | **PASS** | "This tag is turned off." |
| C8 | Removed tag never triggers | **PASS** | after Remove → "isn't registered" |
| C9 | Empty selection refused | **PASS** | "This tag's selection has no apps." |
| C10 | Domain-only selection refused | **PASS** | same |
| C11 | Deleted target surfaced, no fallback | **PASS (UI)** | row shows **"Missing selection"**; no trigger button for that token, so the refusal path is unit-tested only |
| C12 | Reassignment changes the resolved group | **PASS** | same token after reassign → "no apps" |
| C13 | Duplicate tap debounced | **PASS** | "This tap was already handled." |
| C14 | Trigger while a timer is active | **PASS** | "A Timer is already active. Finish it before starting another." |
| C15 | Correct duration / break level used | **PASS** | session ran 30 min, Easy (matches the registration) |
| C16 | Corrupt stored registry | **NOT TESTED** | deliberately not run: the NFC value sits inside the shared `flint_preferences` store, so DataStore's handler intercepts before `NfcRegistrationCodec` (finding D-3) |

## D. UI walkthrough

| ID | Item | Status | Evidence |
|---|---|---|---|
| D1 | NFC entry reachable from Settings | **PASS** | `02-settings.xml` |
| D2 | No-hardware state honest, actions disabled | **PASS** | `03-nfc-screen.xml`: both buttons `enabled=false` |
| D3 | Empty state | **PASS** | "No tags registered yet." |
| D4 | Tag list with alias + group | **PASS** | `09-nfc-list.xml`, 5 rows |
| D5 | Edit form fields and truncation | **PASS** | `11-edit-form.xml` |
| D6 | Alias edit persists | **PASS** | `QA_alias` |
| D7 | Reassignment picker | **PASS** | `16-dropdown.xml`, 3 groups |
| D8 | Enable/disable | **PASS** | switch state changed and persisted |
| D9 | Remove | **PASS** | row gone; token stops resolving |
| D10 | Scoped reset + confirmation copy | **PASS** | `34-reset-dialog.xml`, `35-after-reset.xml` |
| D11 | Reset leaves rules/templates intact | **PASS** | `36-rules.xml` |
| D12 | Back navigation | **PASS** | overlay returns correctly |
| D13 | Text/encoding on screen | **NOT TESTED** | special characters garble in XML dumps; needs human screenshot review |
| D14 | Layout at 200 % font scale | **NOT TESTED** | requires a font-scale pass |
| D15 | TalkBack traversal | **NOT TESTED** | requires manual accessibility run |

## E. Persistence

| ID | Item | Status | Evidence |
|---|---|---|---|
| E1 | Registrations survive force-stop + relaunch | **PASS** | `22-persist2.xml` |
| E2 | Alias survives restart | **PASS** | `QA_alias` after cold restart |
| E3 | Group assignment survives restart | **PASS** | `Sim empty` after cold restart |
| E4 | Duration/break survive restart | **PASS** | session ran 30 min / Easy after restart |
| E5 | Enabled state survives restart | **PASS** | `checked=true` after restart |
| E6 | Removal survives restart | **PASS** | row still absent |
| E7 | Registry storage format | **PASS (inspected)** | value in `flint_preferences` DataStore; no separate NFC file |

## F. Lifecycle and reader ownership

| ID | Item | Status | Evidence |
|---|---|---|---|
| F1 | Background → foreground, no crash/ANR | **PASS** | HOME then resume; no fatal |
| F2 | App-wide reader composed for the tabs | **PASS (source)** | `MainActivity` `NfcForegroundReader(owner="app")`; not observable at runtime |
| F3 | Reader enable/disable on resume/pause | **BLOCKED** | no NFC service on the image — no reader is ever enabled |
| F4 | Ownership hand-off app ↔ NFC screen | **BLOCKED** | same |
| F5 | Adapter off/on handling | **BLOCKED** | can't toggle a radio that doesn't exist |
| F6 | Background/locked device does not trigger | **NOT TESTED** | needs a real radio to prove absence of delivery |
| F7 | F-02 accepted limitation reproduced | **PASS** | idle management screen has no owner; documented, not "fixed" |

## G. Physical NFC (all pending)

| ID | Item | Status |
|---|---|---|
| G1–G44 | Every row of `android-ntag215-checklist.md` | **NOT TESTED** |
| G-W | Tag writer: `Programmed` only on positive read-back | **NOT TESTED** |
| G-I | Interrupted write | **NOT TESTED** |
| G-U | `UnverifiedWrite` path | **NOT TESTED** |
| G-X | Cross-device Android→iOS exchange | **NOT TESTED** |

## H. Findings raised by this matrix

| ID | Finding | Status |
|---|---|---|
| D-1 | ANR `Input dispatching timed out` on cold start under load (13.5 s / 17.4 s starts, load 11–15); not reproduced idle at 0.0 % CPU | **FAIL (environment-suspect)** — retest on hardware via `d1-anr-hardware-retest.md` |
| D-2 | NFC list stale when returned to without recomposition | LOW, cosmetic |
| D-3 | Corrupt-store path not exercised on-device (deliberate) | INFO |
| D-4 | Emulator exposes no NFC | INFO — root cause of every BLOCKED row |

## Tally

| Status | Count |
|---|---|
| PASS | 41 |
| FAIL | 6 (D-1, A10 coverage gap, E-1, E-2 ×2, B5 known) |
| BLOCKED | 3 (F3–F5, plus B6) |
| NOT TESTED | 51 (44 physical + C16, D13–D15, F6, plus the writer sub-cases) |

The PASS count measures **software** behaviour on a device without a radio. No row in this matrix is
physical NFC evidence.
