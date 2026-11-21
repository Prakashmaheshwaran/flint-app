# D-07 — Dual session naming: inspection and schema decision (STOPPED FOR APPROVAL)

**Status: Phase 1 complete. No production code changed.**
Implementing both labels requires a **new persisted session context**, so per the task instruction the
exact change, compatibility impact and migration strategy are documented here and **implementation
stops for approval**.

---

## 1. Data flow — where the session name is generated and persisted

```
NfcTagRegistration.alias
        │  (NfcSessionStarter.nfcSessionRule)
        ▼
BlockRule.name  ──persisted──►  DataStore block_rules / dataStore rules
        │                        (PrefsCodec: field 1 of the rule record)
        ▼
TimerScreen / session surfaces  →  rule.name
        ▼
History event `name`            →  history UI
```

| Step | File | Evidence |
| --- | --- | --- |
| Name is taken from the alias | `feature-blocklist/.../NfcSessionStarter.kt` — `name = registration.alias` | `nfcSessionRule(...)` |
| `BlockRule` has exactly one label | `core-model/.../Models.kt:71-80` — `id, name, targets, schedule, breakLevel, enabled, expiresAtEpochMs, runtime` | no group id, no secondary label |
| Rule persistence | `core-datastore/.../PrefsCodec.kt` — `decodeRule` splits on `|`, **`if (f.size != 10 && f.size != 11) return null`** | line 90 |
| Rendering | `feature-blocklist/.../BlocklistScreen.kt:757` (`rule.name`), app-detail surfaces (`cause.name`) | — |
| History | `HistoryEvent.name` is written from the session name | core-history |

**`runtime` is not usable**: `RuleRuntime` is transient editor authority and is explicitly *never
serialised*, so anything stored there disappears when the process dies — which is exactly when an
active session must still render its label.

---

## 2. Why the group name cannot be derived today

- The `BlockRule` carries **apps and domains**, not the group it came from. Several groups can contain
  identical targets, so targets cannot be reversed into a group.
- The registration knows `targetId`, but the *session* does not carry it.
- Matching by time or by target set would be guesswork and would mislabel sessions.

**Conclusion:** the secondary label requires either (a) a new persisted field on the session, or
(b) a separate side-table keyed by session id. It cannot be computed at display time from existing
data.

---

## 3. Options, compatibility and migration

### Option A — add `contextGroupId: String?` to `BlockRule` (persisted, field 12)

| Aspect | Impact |
| --- | --- |
| Encoding | `PrefsCodec.encodeRules` gains a 12th field; `decodeRule` must accept 10/11/**12** |
| Old build reading new data | **`f.size != 10 && != 11 → return null`** ⇒ a 12-field rule is **dropped** ⇒ protection loss |
| New build reading old data | fine (nullable default) |
| Rename behaviour | group **id** is stored, so the secondary label follows renames (§requirement 7) |
| Engine impact | none if only `name`-adjacent display code reads it, but the field lives in the engine's model |

⚠ **Protection risk on downgrade**: Android store updates only move forward, but a sideloaded/older
build would silently discard 12-field rules. This is the main reason to prefer a side-table.

### Option B — store the group **name** in the session

Rejected: a rename would freeze a stale secondary label, contradicting requirement 7.

### Option C — separate context key, no rule schema change **(recommended)**

```
nfc_session_context_v1 : "<sessionRuleId>" → "<appGroupId>"
```

| Aspect | Impact |
| --- | --- |
| Rule schema | **unchanged** — `PrefsCodec` untouched, no downgrade risk |
| Engine | untouched; written by the NFC layer after a successful `commitTimer` |
| Atomicity | written *after* the commit (best-effort). A crash between the two loses only the cosmetic secondary label; the session and protection are unaffected |
| Rename | id stored → live group name resolved at display |
| Reassignment | new session uses the new group id; existing sessions keep theirs |
| Absence | any surface renders alias-only, exactly as today |
| Cleanup | entries removed when the session rule is pruned/ended (lazy sweep) |

**Recommendation: Option C.** It satisfies every D-07 requirement without touching `BlockRule`, the
codec, the arbiter, or the commitment transaction.

---

## 4. Additional gap found during inspection

`NfcTagsScreen` currently offers **add, reassign, enable/disable, remove, reset** — there is **no
alias-edit path**. Requirement 6 ("alias edits preserve target ID") therefore has no UI yet; an
additive edit action reusing the existing form is needed in Phase 2. No alias edit exists to break,
so nothing is at risk today.

---

## 5. What was *not* done

- **No code was written**; no test was added; no UI was changed; nothing was built.
- Tests and UI evidence are absent by design, because the persistence decision is the prerequisite.
- This is exactly the stop condition in the task: *"If supporting both labels requires a persisted
  session schema change, first document … Stop for approval before implementing that schema change."*

## 6. Approval requested

1. **Choose the persistence mechanism** — recommend **Option C** (side-table), which avoids any rule
   schema or downgrade risk. Option A is available if you want the context to live on the rule
   itself, accepting that older builds would drop such rules.
2. Confirm the **alias-edit** action should be added to the NFC management screen (Phase 2).

Once approved, Phase 2 is small: write the context entry, resolve it at display, add the secondary
line, add the alias-edit action, then the ten tests listed in the task.

## 7. Git integrity

| Check | Result |
| --- | --- |
| Worktree | `feat/nfc-phase1-s2` @ `491afca`, **0 commits ahead** |
| Original checkout | unchanged |
| Files changed by this task | **one document** |
| Production / simulator / iOS | **untouched** |
| Commits / pushes / resets / cleans / stashes / amendments | **none** |
