# Android remediation (AUD-1…AUD-5) — report

**Status:** implemented + tested in the isolated worktree. No physical NFC validation.

---

## 1. Changed files

### Modified

| File | Change |
| --- | --- |
| `core/core-nfc/.../NfcTriggerCoordinator.kt` | **AUD-3** apps-only refusal; **AUD-4** exception→refusal guard |
| `core/core-nfc/.../NfcTagRegistry.kt` | `clear()` on the interface + in-memory impl (**Phase C**) |
| `core/core-nfc/src/test/.../NfcTriggerCoordinatorTest.kt` | +2 regression tests (AUD-3, AUD-4) |
| `core/core-nfc/src/test/.../NfcTagRegistryTest.kt` | +1 test (`clear`) |
| `core/core-datastore/.../NfcTagStore.kt` | `clear()` removes **only** `nfc_tags_v1` (**Phase C**) |
| `feature/feature-blocklist/.../NfcSessionStarter.kt` | **session-id prefix defect fix** (see §3) |
| `feature/feature-nfc/.../NfcTagsScreen.kt` | **new** — full management + registration UI (**Phase B**); replaces `NfcScanScreen.kt` |
| `feature/feature-nfc/build.gradle.kts` | `implementation(project(":core:core-model"))` (AppGroup for the picker) |
| `app/.../MainActivity.kt` | renders `NfcTagsScreen`, shares one registry/coordinator |

### New

| File | Purpose |
| --- | --- |
| `core/core-datastore/src/test/.../NfcTagStoreTest.kt` | **Phase C + Phase D** proofs against the production stores |

Deleted: `feature/feature-nfc/.../NfcScanScreen.kt` (superseded by `NfcTagsScreen`, helpers moved).

**Untouched:** rules engine, arbiter, protection policy, blocking modules, streaks, history, iOS.

---

## 2. Findings resolved

| ID | Fix | Test |
| --- | --- | --- |
| **AUD-1** | `NfcTagsScreen` now supports scan→register, alias entry, group picker, duration/break selection, list, reassign, enable/disable, remove | build + emulator render |
| **AUD-2** | Confirmed reset (`AlertDialog` → `registry.clear()`), scoped to `nfc_tags_v1` | `reset removes only nfc_tags_v1…`, `corrupt data is preserved…` |
| **AUD-3** | Refuse when `group.apps.isEmpty()` **before** the engine is called; message explains the selection has no apps | `a domain-only group is refused before the engine is asked` |
| **AUD-4** | `session.start(...)` wrapped: `CancellationException` rethrown, any other `Exception` → `Refused("Couldn't start the session. Nothing was changed.")` | `an exception from the engine becomes a refusal, never a success` |
| **AUD-5** | Two concurrency tests against `DataStoreEditorCommitmentStore` | `two simultaneous starts create exactly one session`, `a refused concurrent start does not replace the running session` |

---

## 3. ⚠ New defect found by the Phase D tests (and fixed)

`commitTimer` requires id prefix **`CONTRACT_TIMER_ID_PREFIX = "session-timer-v2-"`**
(`EditorCommitments.kt:21`), but `nfcSessionRule` used `BlockRule.SESSION_ID_PREFIX = "session-"`
(`Models.kt:91`). The engine's `require(...)` (`DataStoreEditorCommitments.kt:255`) would have thrown
on **every** NFC start; AUD-4's guard would then have converted it into a permanent silent refusal —
the feature could never start a session.

The concurrency test surfaced it immediately because it exercises the real commitment store:

```
java.lang.IllegalArgumentException: Failed requirement.
  at DataStoreEditorCommitmentStore.commitTimer$lambda$44(DataStoreEditorCommitments.kt:255)
```

Fixed in `NfcSessionStarter` (`CONTRACT_TIMER_ID_PREFIX + "$nowEpochMs-$uniqueId"`). This defect is
**not** in the audit's list and was only reachable by testing against the production store — worth
recording as evidence that Phase D was necessary, not ceremonial.

---

## 4. Test results

### Executed (real)

| Suite | Result |
| --- | --- |
| `:core:core-nfc:test` | **83 tests, 0 failures** |
| `NfcTagStoreTest` (C + D) | **4 tests, 0 failures** |
| `:app:assembleDebug` | **BUILD SUCCESSFUL** (18.9 MB APK) |

### Unrelated failures in the full run (not caused by NFC)

| Task | Result | Nature |
| --- | --- | --- |
| `:core:core-datastore:testDebugUnitTest` | 338 tests, **3 failed** | `java.io.IOException: Unable to rename …C:\Windows\Temp\….tmp` — DataStore file locking on Windows; the third is a null-after-reopen in the same file-based family |
| `:app:testOfflineLegalGenerator` | **4 failures** | protobuf / font licence fixture assertions — legal-text generator, untouched by this work |

**Neither set references NFC code.** They were **not** re-run against the baseline commit, so they are
reported as *unrelated-but-unproven-pre-existing* rather than declared pre-existing.

### Simulated (synthetic payloads — no hardware)

All coordinator/registry/resolver tests use synthetic 16-byte tokens. **None is a physical test.**

---

## 5. Emulator revalidation (no NFC)

Installed the remediation APK and walked Settings → NFC tags:

```
STICKERS & SELECTIONS
NFC tags
This device doesn't have NFC hardware.
Scan a tag
No tags registered yet.
Done
```

Process alive, crash buffer **clean**. "Scan a tag" is disabled because availability is
`Unsupported` — the honest state, and the list correctly renders empty.

---

## 6. Remaining physical blockers (NOT RUN)

| # | Test |
| --- | --- |
| P-1 | Real NTAG215 tap → registration form populated with the real token |
| P-2 | Registered sticker starting a session (now that the id prefix is fixed) |
| P-3 | Targeted apps actually blocking |
| P-4 | Harder-wait behaviour on a real clock |
| P-5 | Background / locked no-op |
| P-6 | OEM variance |
| P-7 | Registry survival across reinstall |
| P-8 | `Disabled` copy on a device |
| P-9 | Reset confirmation dialog on device |

**No physical claim is made.**

---

## 7. Residual minor items

| ID | Item | Mitigation |
| --- | --- | --- |
| AUD-6 | Debounce map is per coordinator instance | one instance at the composition root; engine occupancy is the real guard |
| AUD-7 | "Checking…" can linger if the screen is disposed mid-start | cosmetic |
| — | `ScannerEffect` duplicates part of the old scan screen's wiring | single file now; note for a later extraction |

---

## 8. Git integrity

| Check | Result |
| --- | --- |
| Worktree | `feat/nfc-phase1-s2` @ `491afca`, **0 commits ahead** |
| Original tree | **49 porcelain / 9 staged / 16 unstaged — unchanged** |
| `blocking`, `core-history`, `core-model`, arbiter, protection | **untouched** |
| `ios-app` | **CLEAN** |
| Commits / pushes / resets / cleans / stashes | **none** |
