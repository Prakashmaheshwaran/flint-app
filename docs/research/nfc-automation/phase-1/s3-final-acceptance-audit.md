# S3 — Final acceptance audit (review only, no code changed)

**Worktree:** `feat/nfc-phase1-s2` @ `491afca` · **Original tree:** untouched
**Method:** source inspection with file:line evidence, plus the executed unit suites. No production
file was modified, no test was added, nothing was committed.

---

## 0. Verdict up front

**The execution path is sound but the feature is not usable end to end.** S3 correctly routes a
*known* registration into the existing session engine, with exact-one target matching and correct
refusal semantics. However **there is no way for a user to create, list, edit, or remove a
registration**, so every real tap today resolves to `NOOP_UNKNOWN`. Two engine-contract mismatches
can also surface as exceptions rather than refusals.

**Not ready for user testing. S4 (iOS foundation) is independent and may proceed; fix AUD-1…AUD-4
before S5 copies this pattern.**

---

## 1. Registration and management UX

| Capability | Supported? | Evidence |
| --- | --- | --- |
| Register a scanned Flint tag | ❌ **absent** | `NfcTagRegistry.add` is called **only from tests** (`NfcTagRegistryTest.kt:29,37,39`). No production caller. |
| Assign to an existing app group | ❌ absent | no picker; `targetId` is never chosen in UI |
| Give it an alias | ❌ absent | no text field; `NfcScanScreen` has one button ("Done") |
| View registered tags | ❌ absent | `registry.all()` has no production caller |
| Reassign | ❌ absent | `reassign` called only from tests (`NfcTagRegistryTest.kt:48,56`) |
| Enable / disable | ❌ absent | `setEnabled` called only from tests (`:63`) |
| Remove | ❌ absent | `remove` has no production caller |

`NfcScanScreen` (`feature/feature-nfc/.../NfcScanScreen.kt`) renders exactly four states — Available /
Disabled / Unsupported / last outcome — and never writes a registration. `MainActivity.kt:383`
constructs the registry only to hand it to the coordinator.

### AUD-1 (High) — no registration or management surface

Consequence: the coordinator's happy path (`registry.get != null`) is unreachable in the shipped UI,
so **no sticker can ever start a session**. The scan screen is honest about it ("This sticker isn't
registered on this device."), which is correct but is the only outcome a user can reach.

Not invented here: what the add/edit flow should look like is a product decision (D-07 and the group
picker) and remains open.

---

## 2. Storage recovery

| Requirement | Status | Evidence |
| --- | --- | --- |
| Corrupt data preserved | ✅ | every read decodes the whole document; `add/reassign/setEnabled/remove` all call `readAll()` **before** writing (`NfcTagStore.kt:34,43,52,60`); a decode failure throws first |
| No partial registry returned | ✅ | `NfcRegistrationCodec.decode` returns a list or throws (`NfcStoredRegistryCorrupt`); validated by 6 registry tests |
| No automatic overwrite | ✅ | writes only follow a successful `readAll()`; nothing writes on a failure path |
| Reset affects only `nfc_tags_v1` | ❌ **not implemented** | no reset function exists; the only reference to the key is read/write in `NfcTagStore.kt:72,77` |
| Reset requires confirmation | ❌ **not implemented** | no UI |
| Recovery cannot affect rules/prefs | ⚠️ **by construction only** | the key is separate; but there is no recovery action to verify |

### AUD-2 (High) — no user recovery path

A corrupt registry raises `NfcStoredRegistryCorrupt`, which the screen would surface only if a
registration lookup ran — and it cannot, because the app never registers anything. Today the only
way out of corruption is clearing all Flint data (which also wipes rules). The "Reset NFC tags
(confirmed)" action designed in D-17 does not exist.

---

## 3. Production concurrency

Traced `commitTimer` → `transact` → `dataStore.edit`.

| Question | Finding | Evidence |
| --- | --- | --- |
| Can two triggers create duplicate sessions? | **No.** The occupancy check and the write happen inside **one** DataStore transaction. | `DataStoreEditorCommitments.kt:252` (`transact`), `:260-268` (check + `putEditorRules`), `:272-276` (`dataStore.edit`) |
| Can a trigger replace an existing session? | **No.** The occupied branch returns `Rejected("A Timer is already active…")`; there is no replacement path in this call. | `:260-263` |
| Can a trigger bypass safety checks? | **No.** `hasActiveProtectionRecovery` and the floor/exclusion `require` run inside the same transaction. | `:253`, `:256` |
| Can it leave inconsistent commitment state? | **No.** Rules and `EditorCommitmentState` are written in the same `edit`; a throw aborts the whole transaction. | `:266-268` |

`startSessionIfIdle` (used by other flows) is likewise a single `dataStore.edit` with a
`canStartSession` predicate — `DataStoreStores.kt:95-104`.

**Proof level:** code inspection of transaction boundaries + existing store behaviour tests. **No
NFC-specific concurrent test exists.**

### AUD-4 (High) — nothing catches exceptions from `commitTimer`

`commitTimer` enforces its contract with `require(...)` (`:255-257`) and `check(...)` (`:265`).
`NfcSessionStarter` has **no try/catch** (verified: no `try` in the file). `TimerViewModel` wraps the
same call in `catch (_: Exception)` (`TimerViewModel.kt:321`). So an NFC start that violates a
precondition throws out of `session.start` → out of `coordinator.onTagPayload` → into the screen's
`scope.launch`, where it is an unhandled coroutine exception.

### AUD-3 (High) — a domain-only app group crashes instead of refusing

`nfcSessionRule` accepts a group with **apps or domains** (`NfcSessionStarter.kt:108`), but
`commitTimer` requires **apps** specifically: `require(… rule.targets.apps.isNotEmpty() …)`
(`DataStoreEditorCommitments.kt:256`). A group containing only blocked websites therefore passes our
check and throws inside the engine. The coordinator's emptiness test has the same mismatch
(`NfcTriggerCoordinator.kt:87` checks `apps.isEmpty() && domains.isEmpty()`).

Recommended direction (not implemented): refuse when `group.apps.isEmpty()`, mirroring the engine,
and wrap the start in `try/catch` mapping to `NfcStartResult.Refused(...)`.

### AUD-5 (Medium) — engine atomicity is inspected, not tested from the NFC side

The store has concurrency tests for other flows (`FlintStoresTest`), but nothing exercises two
simultaneous `NfcStartResult` calls. The reasoning above is sound; it is not demonstrated by a test.

---

## 4. Target and execution safety — reconfirmed

| Property | Status | Evidence |
| --- | --- | --- |
| Exact-one app-group matching | ✅ | `NfcTargetResolver.resolve` counts matches (`NfcTargetResolver.kt:17-25`); no `first {}` |
| Deleted target refused | ✅ | `Deleted → NOOP_DELETED_TARGET` (`NfcTriggerCoordinator.kt:82-84`) |
| Ambiguous target refused | ✅ | `Ambiguous → NOOP_AMBIGUOUS_TARGET`, never a fallback |
| No live-selection fallback | ✅ | no live-selection parameter exists anywhere in `core-nfc` or `feature-nfc` |
| Empty selection refused | ⚠️ | refuses only when apps **and** domains are empty (`:87`) — AUD-3 |
| HARDCORE cannot be represented | ✅ | `NfcBreakLevel` has exactly `EASY`, `HARDER` (`NfcTagRegistration.kt:8`) |
| Only `commitTimer` mutates a session | ✅ | grep: 0 occurrences of `startSessionIfIdle`, `endTimerSession`, `deleteIds` in NFC code; the single mutation is `NfcSessionStarter.kt:66` |
| Protection / Harder-wait authoritative | ✅ | `commitTimer` runs `hasActiveProtectionRecovery`, the floor require and `CommitmentPolicy.decide` inside the transaction (`:253-265`) |
| Start-only API | ✅ | `NfcSessionStartPort` declares one method; reflection test passes |

### AUD-6 (Low) — debounce state is per coordinator instance

`lastTapAt` lives in the coordinator (`NfcTriggerCoordinator.kt:76`). One instance is created at the
composition root (`MainActivity.kt:383`), so in practice there is one map; a second instance would
each allow one tap. The engine's occupancy check still prevents duplication.

### AUD-7 (Low) — "Checking…" can linger

If the screen is disposed while `onPayload` is in flight, the coroutine is cancelled and the status
text stays at "Checking…". The start itself may still commit. Cosmetic.

---

## 5. Physical validation — **NOT RUN**

| # | Test | Status |
| --- | --- | --- |
| P-1 | Real NTAG215 tap reaching `NfcScanScreen` → coordinator | **NOT RUN** |
| P-2 | A registered sticker actually starting a session | **NOT RUN** (and currently unreachable — AUD-1) |
| P-3 | Targeted apps actually blocking afterwards | **NOT RUN** |
| P-4 | Harder-wait behaviour on a real clock | **NOT RUN** |
| P-5 | Background / locked-screen no-op | **NOT RUN** |
| P-6 | OEM variance (Samsung / Xiaomi / Oppo) | **NOT RUN** |
| P-7 | Registry survival across reinstall / iOS-style restore | **NOT RUN** (Android backup is disabled) |
| P-8 | `Disabled` NFC state copy on a device | **NOT RUN** |

**No physical or hardware claim is made anywhere in this audit.**

---

## 6. Git integrity

| Check | Result |
| --- | --- |
| Worktree branch / HEAD | `feat/nfc-phase1-s2` / `491afca` — **0 commits ahead** |
| Original tree | `feat/streaks-experience`, **49 porcelain / 9 staged / 16 unstaged — unchanged** |
| `blocking`, `core-history`, `core-model` | **CLEAN** |
| `ios-app` | **CLEAN** |
| Files changed by this audit | **one document only** |
| Commits / pushes / resets / cleans / stashes | **none** |

---

## 7. Findings summary

| ID | Severity | Finding |
| --- | --- | --- |
| **AUD-1** | **High** | No registration/management UI — the feature is unreachable end to end |
| **AUD-2** | **High** | No reset/recovery action or confirmation; corruption is unrecoverable without wiping all data |
| **AUD-3** | **High** | Domain-only group passes the NFC check but violates `commitTimer`'s apps requirement |
| **AUD-4** | **High** | No exception guard around `commitTimer`; `require`/`check` failures escape as unhandled coroutine exceptions |
| **AUD-5** | Medium | Engine atomicity is inspected, not covered by an NFC-level concurrency test |
| **AUD-6** | Low | Debounce map is per coordinator instance |
| **AUD-7** | Low | "Checking…" can persist if the screen is disposed mid-start |
| **AUD-8** | Info | Entry point visible on `Unsupported` devices (deliberate for testability) |

### Positively verified

Exact-one matching, deleted/ambiguous refusal, no live fallback, HARDCORE unrepresentability,
single-mutation surface, transactional duplicate prevention, and no-partial-import storage all hold,
with the evidence cited above.

---

## 8. Recommendation for S4 / S5

- **S4 (iOS foundation + entitlement):** **proceed.** It is independent of the Android UI gap and
  already de-risked by the entitlement checklist.
- **S5 (iOS integration):** only after AUD-3 and AUD-4 are fixed, because the same "engine refuses
  by throwing" shape exists on iOS and would be copied.
- **Before any user-facing Android testing:** AUD-1 and AUD-2 must be built (registration list,
  add/scan/alias/group-picker, enable/disable, remove, confirmed reset).
- **Before release:** AUD-5's concurrency test and all physical rows P-1…P-8.

**Nothing in this audit authorises implementation.**
