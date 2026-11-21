# Android independent acceptance review (S1 → EV-1)

**Read-only.** No file was modified, no commit/push/reset/clean/stash was performed.
Reviewed the **working tree diff** and the implementation, not the reports alone.

Evidence key: **S** source inspection · **T** executed tests · **E** executed on the emulator ·
**P** requires physical NFC hardware (not verified) · **X** blocked by environment.

---

## 1. Checks 1–14

| # | Claim | Evidence | Result |
| --- | --- | --- | --- |
| 1 | S2 payload contract implemented consistently | **S** `NfcPayload` (19 bytes, version `0x01`, 16-byte token, flags ignored on read, CRC-8/ATM over 0–17, MIME `application/x-flint-nfc`); **T** 83 core-nfc tests incl. all four shared vectors + `0xF4` KAT + 152-bit corruption; **E** version-2 / bad-CRC / zero-token / wrong-length all rejected | ✅ |
| 2 | Register / reassign / enable / remove / reset behave | **S** `NfcTagRegistry` + `DataStoreNfcTagStore` + `NfcTagsScreen`; **T** registry 15 + store 4; **E** list rendered seeded records, reset dialog + confirm worked | ✅ |
| 3 | Reset affects only `nfc_tags_v1` | **S** `clear()` → `prefs.remove(PrefsKeys.NFC_TAGS)` only (`NfcTagStore.kt`); **T** `reset removes only nfc_tags_v1 and leaves rules untouched` asserts a `block_rules_v1` sentinel survives | ✅ |
| 4 | Corrupt data preserved, no partial read, no auto-overwrite | **S** every mutation calls `readAll()` **before** writing; decode throws `NfcStoredRegistryCorrupt` and returns no list; **T** `corrupt data is preserved…` (including a refused write leaving bytes intact) | ✅ |
| 5 | Resolution rejects deleted / ambiguous / empty / domain-only | **S** `NfcTargetResolver` counts matches (never `first {}`); coordinator refuses `apps.isEmpty()`; **T** resolver 7 + coordinator cases; **E** domain-only and empty both → "This tag's selection has no apps." | ✅ |
| 6 | Session ids satisfy `commitTimer` | **S** `CONTRACT_TIMER_ID_PREFIX` ("session-timer-v2-") + future `expiresAtEpochMs` + `schedule == null`; **T** the Phase-D concurrency tests would throw at `DataStoreEditorCommitments.kt:255` if the prefix were wrong — they pass, and they *did* fail before the fix | ✅ |
| 7 | `CancellationException` rethrown | **S** explicit `catch (cancelled: CancellationException) { throw cancelled }` before the generic catch | ⚠️ **S only — no test drives this path** (finding A-1) |
| 8 | Other commitment failures handled without false success | **S** generic `catch (Exception)` → `NfcStartResult.Refused(...)`; **T** `an exception from the engine becomes a refusal, never a success` | ✅ |
| 9 | Concurrent starts cannot replace an active session | **T** `two simultaneous starts create exactly one session` (1 Applying / 1 Rejected / 1 persisted) and `a refused concurrent start does not replace the running session` (original id survives) | ✅ |
| 10 | Protection / arbiter / commitment remain authoritative | **S** the only mutation is `commitments.commitTimer` inside one `dataStore.edit`; `git status` shows **no diffs** in arbiter, protection policy, or blocking modules | ✅ |
| 11 | Reader lifecycle and unsupported-device behaviour | **T** 18 lifecycle tests (idempotent enable/disable, pause, dispose, flapping availability, late callbacks); **E** Unsupported state, disabled scan button, no crash | ✅ |
| 12 | `NfcSimulatorActivity` debug-only and absent from release | **S** lives in `app/src/debug`; **APK scan** (see §3) | ✅ |
| 13 | No simulator bypasses production validation/safety | **S** it constructs the production `NfcTriggerCoordinator`/registry/`NfcSessionStarter` and calls `onTagPayload`; **E** a valid registered tag was still refused by the real safety gate | ✅ |
| 14 | No unrelated modules altered | **S** diff touches only `app`, `core-nfc`, `core-datastore`, `feature-blocklist` (dep + new starter), `feature-nfc`, `settings` row; `core-model`, `blocking/**`, `core-history`, `ios-app` **clean** | ✅ |

---

## 2. Findings

| ID | Severity | Finding |
| --- | --- | --- |
| **A-1** | **Low** | The `CancellationException` rethrow is **source-verified only**. No test cancels a start mid-flight, so "not swallowed" is argued, not proven. A test with a suspending port that is cancelled would close this. |
| **A-2** | Info | The 3 DataStore and 4 legal-generator failures are **now proven pre-existing** (§4), not merely assumed. |
| **A-3** | **Low** | **Release lint has not run** for the NFC code (§5). `assembleRelease` needed lint tasks excluded to produce an APK. |
| **A-4** | Info | `NOOP_AMBIGUOUS_TARGET` is unreachable through the app because `GroupsStore.upsert` replaces by id; it is only reachable from corrupt/hand-edited storage (unit-tested). |
| **A-5** | Info | The started session is named after the tag alias. That satisfies the S3 design but still depends on the open decision **D-07** (alias as session name). |

No High or Critical findings.

---

## 3. Release-exclusion evidence (re-verified)

| APK | contains `NfcSimulatorActivity` |
| --- | --- |
| `app-debug.apk` (18.9 MB) | **true** (positive control) |
| `app-release.apk` (3.2 MB) | **false** |

Method: every `classes*.dex` read and searched as raw bytes. The release APK still contains
`NfcTagsScreen`, so the scan is not a blanket false negative.

---

## 4. Outstanding test failures — baseline investigation

Run at the **base commit `491afca`** in a temporary detached worktree (created, measured, removed;
neither existing tree touched):

```bat
git worktree add C:\Windows\Temp\opencode\flint-baseline-ev1 --detach 491afca
cd …\android-app
gradlew :core:core-datastore:testDebugUnitTest --tests AccessStateStoreTest \
        --tests OpenCreditStoreTest --tests TimeLimitBootstrapMigrationTest
gradlew :app:testOfflineLegalGenerator
```

| Suite | Baseline (491afca) | With NFC work | Verdict |
| --- | --- | --- | --- |
| `:core:core-datastore:testDebugUnitTest` | **39 tests, 3 failed** — `AccessStateStoreTest.actualDataStoreReopen…`, `OpenCreditStoreTest.PC-70 …`, `TimeLimitBootstrapMigrationTest.PC_70_PC_71 …` | same 3, same names | **Proven pre-existing** |
| `:app:testOfflineLegalGenerator` | **FAILED (failures=4)**, identical assertions | identical | **Proven pre-existing** |

Failure natures: two are `java.io.IOException: Unable to rename …\AppData\Local\Temp\….tmp` (DataStore
file locking on Windows), one is a null-after-reopen in the same real-file family; the legal failures
are licence-fixture assertions (protobuf/fonts). **None involve NFC code.**

---

## 5. Release lint status

Blocked offline:

```
Execution failed for task ':feature:feature-nfc:lintVitalAnalyzeRelease'
> Could not download annotation-experimental-1.4.0.aar (androidx.annotation:annotation-experimental:1.4.0):
  No cached version available for offline mode
```

**To run it:** a network-enabled build (or a pre-seeded Gradle cache containing
`androidx.annotation:annotation-experimental:1.4.0`), then

```bat
gradlew :app:lintVitalRelease :feature:feature-nfc:lintRelease --no-daemon
```

Until then, no lint verdict exists for the NFC sources — including the new debug activity and the
manifest addition.

---

## 6. Not verified

**Physical hardware (P):** real NTAG215 read · real session start and blocking · Harder wait on a real
clock · background/locked no-op · OEM variance · `Disabled` copy on a device · reinstall survival ·
reader-mode enable/disable on real hardware.

**Environment (X):** release lint · full-suite green status (blocked by the proven pre-existing
failures) · iOS parity.

---

## 7. Git integrity

| Check | Result |
| --- | --- |
| Worktree | `feat/nfc-phase1-s2` @ `491afca`, **0 commits ahead** |
| Original checkout | `feat/streaks-experience`, unchanged |
| Temp baseline worktree | created, measured, **removed** (registration + directory) |
| Files changed by this review | **none** |
| Commits / pushes / resets / cleans / stashes | **none** |

---

## 8. Recommendation

**Acceptable for a debug-only, physical-validation-pending feature**, with A-1 and A-3 closed before
release. The safety-critical properties (no execution for invalid/unknown/disabled/deleted/ambiguous/
empty targets, no live fallback, single mutation point, transactional duplicate prevention, reset
scoping, corrupt-data preservation) are verified by executed tests and, where reachable, on the
emulator.
