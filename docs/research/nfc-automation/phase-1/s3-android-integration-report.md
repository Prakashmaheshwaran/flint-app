# S3 — Android integration: tag → app group → existing session pathway

**Status:** implemented in the isolated worktree; compiled, unit-tested (80/80), emulator-checked.
**No physical tag has ever been read.** Session triggering from a real NTAG215 is NOT RUN.

---

## 1. Changed files

### New (S3)

| File | Purpose |
| --- | --- |
| `core/core-nfc/.../NfcTagRegistration.kt` | schema-2 record + validation + token canonicalisation |
| `core/core-nfc/.../NfcTagRegistry.kt` | registry interface, in-memory impl, all-or-nothing codec |
| `core/core-nfc/.../NfcTargetResolver.kt` | count-based target resolution + registration gate |
| `core/core-nfc/.../NfcTriggerCoordinator.kt` | orchestration + `NfcSessionStartPort` + outcome copy |
| `core/core-datastore/.../NfcTagStore.kt` | DataStore registry (`nfc_tags_v1`) |
| `feature/feature-blocklist/.../NfcSessionStarter.kt` | the only bridge into the Timer safety/commitment path |
| tests (4 files) | registry, resolver, coordinator, plus description updates |

### Modified

| File | Change |
| --- | --- |
| `core/core-datastore/build.gradle.kts` | `api(project(":core:core-nfc"))` |
| `core/core-datastore/.../DataStoreStores.kt` | `NFC_TAGS = stringPreferencesKey("nfc_tags_v1")` |
| `core/core-datastore/.../FlintPreferences.kt` | `nfcTags(context)` accessor |
| `feature/feature-blocklist/build.gradle.kts` | `implementation(project(":core:core-nfc"))` |
| `feature/feature-nfc/.../NfcScanScreen.kt` | `onPayload` boundary; renders coordinator outcomes |
| `app/.../MainActivity.kt` | composition root: builds the coordinator, passes `onPayload` |

**Untouched:** decision engine, arbiter, blocking modules, protection policy, streaks, history,
iOS, entitlements/Xcode, existing app-group ids.

---

## 2. Registration and storage

Schema-2 record: `tokenHex`, `alias`, `targetKind` (APP_GROUP), `targetId`, `durationMinutes`,
`breakLevel` (EASY | HARDER — HARDCODE excluded by the type), `enabled`, `createdAtMs`, optional
`uidHintHex`, `schemaVersion = 2`.

Storage: `stringPreferencesKey("nfc_tags_v1")` in the existing preferences DataStore, in its own key
so deleting NFC data can never touch a rule.

| Requirement | Implementation |
| --- | --- |
| Token is identity | registry key = canonical 32-hex token; UID never used |
| Duplicate refused | `add` returns `DUPLICATE_TOKEN`, original preserved |
| Corrupt value preserved | every read decodes the whole document; a bad document throws `NfcStoredRegistryCorrupt` **before any write** |
| Whole-load rejection | bad header / format / record shape / target kind / schema / duplicate token in document all reject the entire load |
| Never partial import / no auto-overwrite | decoding returns a list or throws; writes only happen after a successful read |
| Explicit recovery | the UI surfaces the error; recovery is user-initiated (reassign/remove/reset), never automatic |

---

## 3. Resolution and the ambiguity guard

`NfcTargetResolver.resolve(groups, targetId)` counts matches:

| Matches | Result |
| --- | --- |
| 0 | `Deleted` → `NOOP_DELETED_TARGET` |
| 1 | `Single(group)` |
| ≥2 | `Ambiguous` → `NOOP_AMBIGUOUS_TARGET` |

Never `first { }`. Never falls back to the live selection (there is no such parameter anywhere in the
NFC code). The same gate (`checkRegistrationTarget`) is used at registration and reassignment.

---

## 4. Session integration and safety proof

Registered tag → decoded payload → debounce → registry → enabled → resolution → non-empty →
`NfcSessionStarter.start(group, registration)`.

`NfcSessionStarter` performs exactly what `TimerViewModel.start()` performs:

```kotlin
val freshSafety = safety()                       // loadEditorSafety(appContext)
val stamp = protectionClock()
val unavailable = timerPrerequisiteFailure(protectionStatus.value, loadPermissions(), livePathA(), stamp)
    ?: if (!freshSafety.resolved) "Calling or Home safety could not be checked…" else null
if (unavailable != null) return NfcStartResult.Refused(timerStartFailureText(unavailable))
val rule = nfcSessionRule(registration, group, now(), newId())
return when (val result = commitments.commitTimer(rule, stamp, freshSafety)) { … }
```

| Safety property | Evidence |
| --- | --- |
| Start-only | `NfcSessionStartPort` declares exactly **one** method (`start`), asserted by reflection |
| No direct store bypass | grep: **0** occurrences of `startSessionIfIdle`, `endTimerSession`, `deleteIds` in NFC code |
| Existing authority kept | the only mutation is `commitments.commitTimer(...)` (`NfcSessionStarter.kt:66`) |
| No confirmation bypass | `EditorSafety` + the prerequisite gate are the same ones the Timer uses |
| No UID authentication | UID is not read; the token is the only key |
| No live fallback | no live-selection parameter exists in the NFC path |
| No duplicate execution | 2 s per-token debounce (UX) **plus** the engine's atomic session path (correctness) |
| Empty selection | refused before any commit |
| Harder-wait accounting | inherited from `commitTimer`; the rule is an ordinary `session-` rule |

---

## 5. Tests — 80 passed, 0 failed (all **SIMULATED**: synthetic payloads, no hardware)

| Suite | Tests |
| --- | --- |
| `NfcCapabilityTest` | 5 |
| `NfcReaderLifecycleTest` | 18 |
| `NfcPayloadTest` | 10 |
| `NfcTagDescriptionTest` | 11 |
| `NfcTagRegistryTest` | 14 |
| `NfcTargetResolverTest` | 7 |
| `NfcTriggerCoordinatorTest` | 15 |

### The 15 required cases

| # | Case | Test | Result |
| --- | --- | --- | --- |
| 1 | Valid registered tag | `a valid registered tag starts exactly one session` | ✅ |
| 2 | Unknown token | `an unknown token never reaches the session port` | ✅ |
| 3 | Disabled registration | `a disabled registration never starts` | ✅ |
| 4 | Deleted target | `a deleted target reports deleted and never starts` | ✅ |
| 5 | Ambiguous target | `duplicate target ids … never fall through to the first match` | ✅ |
| 6 | Empty selection | `an empty selection is refused` | ✅ |
| 7 | Malformed payload | `a malformed payload never reaches the registry or the port` | ✅ |
| 8 | Duplicate taps | `repeated taps inside the window execute once` | ✅ |
| 9 | Two-tag race | `a second tag while a session is active is refused by the engine` | ✅ |
| 10 | Active session | `an engine refusal is surfaced with the engine's own message` | ✅ |
| 11 | Unresolved safety | `an unresolved safety prerequisite refuses and starts nothing` | ✅ |
| 12 | Corrupt storage | 6 `NfcTagRegistryTest` cases (bad header/format/shape/schema/kind/duplicate) | ✅ |
| 13 | Reassignment | `reassignment changes which group a tag resolves to` | ✅ |
| 14 | No live fallback | `a missing target never falls back to another saved group` | ✅ |
| 15 | Start-only surface | `the session port exposes exactly one operation` | ✅ |

### Build

| Check | Result |
| --- | --- |
| `:core:core-nfc:test` | **BUILD SUCCESSFUL — 80/80** |
| `:feature:feature-nfc:compileDebugKotlin` | **BUILD SUCCESSFUL** |
| `:feature:feature-blocklist:compileDebugKotlin` | **BUILD SUCCESSFUL** |
| `:app:assembleDebug` | **BUILD SUCCESSFUL** (18.9 MB APK) |

---

## 6. Emulator (no NFC)

Installed the S3 APK; opened Settings → NFC tags:

```
FOREGROUND SCANNING | NFC tags
This device doesn't have NFC hardware.
NFC tags are unavailable here. Nothing else in Flint is affected.
Done
```

Process alive (pid 2104); crash buffer clean; no `FATAL EXCEPTION`.

The tag path cannot run here: the emulator has no NFC service and no tag injection.

---

## 7. Physical blockers (NOT RUN)

| # | Blocker |
| --- | --- |
| P-1 | A real NTAG215 tap reaching the coordinator |
| P-2 | The started session actually blocking the mapped apps |
| P-3 | Harder-wait behaviour on a real clock |
| P-4 | Background/locked no-op behaviour |
| P-5 | OEM variance |
| P-6 | Registry persistence across a real reinstall/backup cycle |

---

## 8. Git

| Check | Result |
| --- | --- |
| Worktree | `feat/nfc-phase1-s2` @ `491afca` |
| Original tree | **49 porcelain / 9 staged / 16 unstaged — unchanged** |
| `ios-app` | **CLEAN** |
| Commits / pushes / resets / cleans / stashes | **none** |
| S3 / iOS / cross-platform validation | S3 done; iOS **not started** |
