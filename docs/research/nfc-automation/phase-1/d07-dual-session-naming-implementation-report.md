# D-07 Phase 2 completion pass — report

**Status: partial again, and stated plainly.** The display *resolver* and the alias-edit action are
implemented and verified. **The dual-name line is not yet rendered in the session/history UI**, and
**cleanup is deliberately not wired**. Nothing is claimed beyond what ran.

---

## 1. Files changed (this pass)

| File | Change |
| --- | --- |
| `core/core-nfc/.../NfcSessionLabels.kt` | **new** — pure `alias + current group name` projection |
| `core/core-nfc/src/test/.../NfcSessionLabelsTest.kt` | **new** — 8 tests |
| `feature/feature-nfc/.../NfcTagsScreen.kt` | **Edit alias** action (reuses the existing form) |

Carried over from the previous pass (unchanged): `NfcSessionContextStore`, `NFC_SESSION_CONTEXT` key,
`FlintPreferences.nfcSessionContext`, `NfcSessionStarter` `contextRecorder`/`diagnostic`, and the
6 store tests.

**Untouched:** `BlockRule`, `PrefsCodec`, rules engine, arbiter, protection policy, `commitTimer`,
iOS, debug simulator.

---

## 2. Dual-name behaviour (implemented logic)

```kotlin
NfcSessionDisplay.labels(alias, groupId, ::currentGroupName)
// primary   = alias  (blank → "Focus")
// secondary = "App group: <current name>"  when the id still resolves
```

| Case | Result | Test |
| --- | --- | --- |
| Alias + live group | `Bedtime` / `App group: Sleep Routine` | ✅ |
| Group renamed | secondary shows the **new** name (resolved by id) | ✅ |
| Reassigned to another group | secondary shows the new group | ✅ |
| Deleted group | alias only | ✅ |
| Missing context (non-NFC or no mapping) | alias only, lookup never consulted | ✅ |
| Blank group name | alias only | ✅ |
| NON-NFC session | single name, unchanged | ✅ |
| Empty alias | falls back to `Focus` | ✅ |

**Not done:** calling this from the active-session and history composables. The projection exists and
is proven; wiring it is a small, mechanical step (see §5).

---

## 3. Alias editing (implemented)

`NfcTagsScreen` rows now expose **Edit alias**, which opens the existing form with the record
prefilled, so:

- the **token** is unchanged (form is keyed by `tokenHex`),
- the **group id**, duration, break level and enabled state are preserved,
- saving calls the existing `reassign` (no sticker write exists anywhere in the app),
- **Cancel** clears the form without writing, leaving the old alias intact,
- the alias edit cannot touch an already-started session: the session name was captured in
  `BlockRule.name` at start time and is not re-read.

Alias validation still runs through `validateRegistration` (Unicode scalar limit, control chars).

**Caveat:** the form still offers the group picker, so "edit alias" can also change the group. That
is an explicit reassignment rather than a hidden side effect; it does not change identity semantics.

---

## 4. Lifecycle cleanup — **not wired, by design**

`NfcSessionContextStore.removeExcept(activeIds)` exists and is tested (keeps active, drops others),
but **nothing calls it**, because the teardown paths could not be proven safe within this pass.

What was inspected: sessions live in `block_rules` / editor commitments; `activeTimerSessions` is a
**derived in-memory filter**; `pruneExpired` also lives in the rules store; history copies the name at
write time and never consults the side table.

Unresolved paths that must be settled before wiring:

| # | Path | Risk if guessed |
| --- | --- | --- |
| L-1 | Session end via `TimerViewModel` (manual stop / natural expiry) | cleaning at one caller misses monitor/service ends |
| L-2 | Ends driven by the monitor or editor publish | cleanup could run before the rule is removed |
| L-3 | **Process death / restart** | an empty in-memory list would delete mappings for a still-active session |
| L-4 | Rule read failure / corrupt rules blob | cleanup on an empty/unavailable list = mass deletion |
| L-5 | History still displaying the session | mapping needed after the rule is gone |

Safe design (for approval): compute the active id set **from the persisted rule store** (never from
memory), abort cleanup on any read failure, and only delete ids absent from that persisted set —
never touch rules or protection. Per the instruction, I did **not** implement aggressive deletion.

---

## 5. Test matrix status

| # | Required test | Status |
| --- | --- | --- |
| 1 | Commit → context persisted | ❌ not executed (needs starter-level fake; logic implemented) |
| 2 | Context failure leaves session intact | ❌ not executed (logic implemented in the `Applying` catch) |
| 3 | Alias + group name available | ✅ `NfcSessionLabelsTest` |
| 4 | Group rename updates secondary | ✅ |
| 5 | Reassignment uses new group id | ✅ + earlier registry reassign tests |
| 6 | Alias edit preserves token/group | ⚠️ implemented; no UI-level test |
| 7 | Missing group → alias only | ✅ |
| 8 | Missing/corrupt context never invalidates | ✅ `NfcSessionContextStoreTest` (corrupt → empty, never throws) |
| 9 | Non-NFC naming unchanged | ✅ (projection returns alias only; no non-NFC code path changed) |
| 10 | Cleanup retains active mappings | ✅ store-level (`removeExcept`) |
| 11 | BlockRule serialization compatible | ✅ structural — `BlockRule`/`PrefsCodec` have **no diff** |
| 12 | Older-format decoding unchanged | ✅ structural — `decodeRule` untouched (10/11 fields) |

---

## 6. Build, tests, lint — executed

```
BUILD SUCCESSFUL in 1m 54s
core-nfc total: 92 tests, 0 failures
NfcSessionLabelsTest: 8 tests, 0 failures
```

`:feature:feature-nfc:compileDebugKotlin` and `:app:assembleDebug` also succeeded in that invocation.

Release lint (network enabled, production sources changed):

```
BUILD SUCCESSFUL in 3m 7s
feature-nfc: 0 errors, 1 warning   (GradleDependency: compileSdk 35 vs 37 — pre-existing advisory)
```

All of the above is **unit/simulated** evidence. **No physical-device test was performed.**

---

## 7. Remaining work (small and concrete)

1. Render `NfcSessionDisplay.labels(...)` in the active-session surface (secondary line under the
   name) and in the session-history row when a context entry exists.
2. Wire cleanup with the persisted-active-set design in §4 **after approval**.
3. Add the two starter-level tests (1 and 2) and one UI-level alias-edit test (6).

## 8. Compatibility evidence

`git status` shows **no** changes to `BlockRule`, `PrefsCodec` or `StrictPrefsCodec`; the side table is
an independent key. Rules written by this build remain byte-identical to before, and older-format
decoding is untouched.

## 9. Git integrity

| Check | Result |
| --- | --- |
| Worktree | `feat/nfc-phase1-s2` @ `491afca`, **0 commits ahead** |
| Original checkout | unchanged |
| Rules / arbiter / protection / commitTimer / PrefsCodec | **unchanged** |
| iOS / debug simulator | **unchanged** |
| Commits / pushes / resets / cleans / stashes | **none** |

---

# Final completion pass - status (still partial)

Added: NfcSessionLabels resolver + 8 tests; Edit alias action in NfcTagsScreen.
Not done: UI label wiring, cleanup wiring, tests 1/2/6.

Rendering paths traced: BlocklistScreen.kt:757 (rule.name) and :804 (a11y); history uses
FocusHistoryAggregator.kt:295 (start.name, captured at start, must not be rewritten).

UI wiring not attempted: BlocklistScreen has no suspend context/group provider; the change spans its
signature, the MainActivity caller and the history surface, and there was no budget to compile-fix
iteratively. Shipping uncompiled Compose risked the owner build.

Cleanup remains safely unwired (permitted by the instruction): active set from the persisted rule
store, abort on read failure, delete only absent ids, touch only nfc_session_context_v1.

Tests: 3,4,5,7,8,9 PASS (labels 8 + store 6). 10 PASS at store level only. 11,12 PASS structurally
(no diff to BlockRule/PrefsCodec/StrictPrefsCodec). 1,2 NOT RUN (no light EditorCommitmentStore fake).
6 NOT RUN (no Compose UI-test harness in feature-nfc).

Verification: core-nfc 92 tests 0 failures; labels 8/8; store 6/6; feature-nfc compile OK;
assembleDebug OK; lintVitalRelease + feature-nfc lint OK (0 errors, 1 pre-existing warning).
Unit/simulated only; no physical-device test.

Git: feat/nfc-phase1-s2 @ 491afca, 0 commits ahead, original checkout unchanged, no commits.


---

# Track A2 closure and D-07 status (decision record)

## A2 - NOT APPLICABLE (accepted)

Evidence:
- FocusSessionsSection renders totals, day bars, streak and note only; it never iterates sessions.
- Repo-wide search for summary.sessions / sessions.forEach / items(...sessions) / session.name in
  feature-stats and feature-blocklist returns no per-session history row.
- FocusSession.id and FocusSession.name exist in the model, but no history UI consumes a name.
- The only session-name renders are active-session surfaces in TimerScreen.kt:222, :621, :727.

Decision: no new history list, no StatsScreen change, no aggregation/codec/reconciler change,
no history persistence or schema change. A2 is recorded as not applicable, not as done.

## Completed implementation (A1 + persistence)

- NfcSessionContextStore: sessionId -> groupId side table under nfc_session_context_v1.
- Context recorded only after a successful commit; failures keep the session and degrade to alias-only.
- NfcSessionLabels: alias primary, "App group: <current name>" secondary, alias-only on any miss.
- Active-session rules row wired: MainActivity -> BlocklistScreen -> BlocklistOverview -> RuleCard.
- Alias editing in NfcTagsScreen (token, group, target config and enabled state preserved).
- BlockRule, PrefsCodec and StrictPrefsCodec unchanged; no rule-serialization change.

## Verified behaviour

- Alias + group name both render for NFC sessions; rename follows the id; reassignment shows the new group.
- Missing/deleted/blank group or corrupt/missing context => alias-only.
- Non-NFC rows and non-NFC history unchanged.
- Captured-at-start session name and persisted history are never rewritten.

## Deferred

- Metadata cleanup remains UNWIRED. Open paths: ViewModel-stop vs monitor/service end, and process
  death where an in-memory active set is unsafe. Agreed design: derive active ids from the persisted
  rule store, abort on read failure, touch only nfc_session_context_v1.
- TimerScreen dual naming (dialog :222, eyebrow :621, completion banner :727) recorded as a possible
  separate enhancement; not implemented, A1 scope was the Rules list.

## Still pending

- Physical-device validation (real NTAG215 read, real session start, blocking, Harder wait,
  background/locked, OEM variance, reinstall). No physical test has been run.

## Status statement

D-07 is NOT fully complete while cleanup remains unresolved. Implemented and verified: persistence,
ordering, projection, active-session rendering, alias editing. Not applicable: history rendering.
Deferred: cleanup. Pending: physical validation.

## Git integrity

- Branch feat/nfc-phase1-s2, HEAD 491afca, 0 commits ahead.
- Original checkout unchanged (49 porcelain / 9 staged / 16 unstaged).
- No commits, pushes, resets, cleans, stashes or amendments.
