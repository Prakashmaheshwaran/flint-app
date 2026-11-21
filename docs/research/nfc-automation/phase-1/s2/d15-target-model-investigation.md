# D-15 — Target model investigation and recommendation

**Status: entity and record shape APPROVED conditionally (D-15).**
The identifier was investigated further after approval — see `d15-id-collision-analysis.md`. No
decision recorded here has been implemented, and no identifier was changed.

---

## 1. What the models actually are (verified in source)

### iOS

| Entity | Fields | Persisted at | Notes |
| --- | --- | --- | --- |
| `FlintSession` | `id`, `name`, `breakLevel`, `schedule?`, `allowListMode`, `enabled` | App Group `flint.sessions` | a saved **session preset**; carries no app targets |
| `FlintAppGroup` | `id`, `name`, `selection: FamilyActivitySelection` | App Group `flint.appGroups` | a saved **named target selection** |
| live selection | `FamilyActivitySelection` | App Group `flint.selection` | the single "current" selection |
| rules | `FlintScheduleRule`, `FlintLimitRule`, `FlintOpenLimitRule` | `flint.rules`, `flint.limits`, `flint.openLimit.rules` | **time/usage-driven**, not launchable on demand |

### Android

| Entity | Fields | Persisted at | Notes |
| --- | --- | --- | --- |
| `BlockRule` | `id`, `name`, `targets`, `schedule?`, `breakLevel`, `enabled`, `expiresAtEpochMs?` | DataStore `block_rules_v1` | `schedule == null` + expiry = a **one-shot session**, lazily garbage-collected → not a durable target |
| `AppGroup` | `id`, `name`, `apps`, `domains` | DataStore `app_groups_v1` | a saved **named target selection** ("convenience layer only, never consulted by the engine") |
| `timerPresets` | built-in | code | **not user-saved** |
| `Schedule` | days/start/end | inside `BlockRule` | time-driven only |

---

## 2. The decisive precedent

`FlintShortcutsRunner.resolveSelection(for:)` — **the existing automation surface**:

```swift
static func resolveSelection(for request: FlintSessionRequest) -> FamilyActivitySelection? {
    let store = FlintGroupStore()
    if let id = request.appGroupID {
        return store?.loadAppGroups().first(where: { $0.id == id })?.selection
    }
    return store?.loadSelection()
}
```

Shortcuts already identifies its target by **app-group id**, resolves it by id at start time, and
falls back to the live selection. `FlintFocusFilter.swift:91` and
`FocusFilterController.swift:139` do the same. Android resolves groups through
`GroupsStore.groups` with `AppGroup.id`.

---

## 3. Evaluation against your questions

| Question | Answer |
| --- | --- |
| Which existing entity should a tag launch? | A **saved app-group selection** (`FlintAppGroup.id` / `AppGroup.id`), plus session parameters (duration, break level) held in the registration |
| Which identifier is stable across restarts? | The app-group `id` — persisted inside the stored record, independent of display name, ordering, or UI state |
| Can the target be deleted / renamed / disabled / recreated? | **Deleted** → id disappears → target invalid. **Renamed** → id unchanged (label is display-only). **Disabled** → groups have no enabled flag; "disable" is expressed by disabling the *registration*, not the group. **Recreated** → new id; the old reference becomes invalid (honest refusal, never a silent re-bind) |
| How does the engine determine validity? | By **presence**: `loadAppGroups().first(where: id) != nil` (iOS) / `groups` contains id (Android). The engine itself never consults groups — the adapter resolves before starting |
| Can one tag reference a routine with multiple rules? | **No.** Flint has no multi-rule "routine" entity. A group is a *target selection*, not a rule set. Multi-rule launching would be a new product concept (out of scope) |
| What if the target changes after registration? | The tag follows the group **live**: editing which apps are in the group changes what the tag blocks. If the group is emptied or deleted, the tap refuses with an honest message |

---

## 4. Recommendation

> **Canonical target identifier: the saved app-group id** —
> `FlintAppGroup.id` on iOS, `AppGroup.id` on Android —
> with `durationMinutes` and `breakLevel` stored in the **registration**, not on the tag.

### Why this one

1. **It is the only entity that exists and is user-saved on both platforms.** `FlintSession` has no
   Android counterpart; Android's one-shot `BlockRule` is a runtime artifact, not a durable target.
2. **It matches the existing automation contract.** Shortcuts and Focus Filter already do
   `appGroupID → selection`. NFC reusing that is continuity, not a new concept.
3. **It is stable** — persisted, independent of name and ordering.
4. **It keeps the engine authoritative.** Groups are never consulted by `BlockDecisionEngine`; the
   adapter expands the selection into a normal session through the existing start path.
5. **It avoids every prohibited choice** — no display names, no array positions, no transient UI ids,
   no invented parallel "routine" ids.

### What the registration must therefore carry (schema v2, **proposed**)

```
targetKind      = "app_group"          // explicit, so future kinds are additive
targetId        = <app group id>       // opaque
durationMinutes = 1..1440
breakLevel      = EASY | HARDER        // HARDCORE excluded in v1 (requires confirmation)
```

This is a **record schema bump** from 1 → 2. No data exists in the field, so no migration is needed;
the current contract tests use schema 1 and would need updating when this is implemented — **not done
now**, pending your approval.

---

## 5. Risks and open points

| # | Point | Consequence |
| --- | --- | --- |
| T-1 | iOS group ids are `UUID().uuidString.prefix(8)` — **32 bits** | Collision improbable for personal use but not impossible. Keep treating ids as opaque; uniqueness is enforced at creation by existing code. Worth noting, not worth changing now |
| T-2 | A tag follows the group's **current** contents | Editing a group silently changes what the tag blocks. Document it; consider a "this tag currently blocks N apps" line in the tag screen |
| T-3 | An **empty** group | Refuse with an honest message rather than starting an empty session |
| T-4 | `allowListMode` | Groups carry no allow-list flag; v1 tags start ordinary block sessions only |
| T-5 | Android `AppGroup` has no `enabled` flag | Registration-level enable/disable covers it |
| T-6 | Cross-device registries are independent | A tag registered on one device is simply unknown on another (already documented) |

---

## 6. Alternatives rejected (for the record)

| Alternative | Why rejected |
| --- | --- |
| `FlintSession.id` / `BlockRule.id` | No cross-platform equivalent; Android one-shot rules are garbage-collected |
| Schedule rule id | Schedules are time-driven; "launching" one has no defined meaning |
| Display name | Explicitly prohibited; renames would break mappings |
| Live `flint.selection` | Mutable global state with no identity — cannot be referenced stably |
| New "routine" entity | A parallel concept, explicitly out of scope |

**Awaiting your approval of the app-group target id and the schema-2 record shape.**

---

## 7. Final identifier recommendation (after the ID investigation)

The app-group entity and schema-2 record were approved subject to an eight-character-ID check. That
check is complete (`d15-id-collision-analysis.md`) and the conclusion is:

> **Keep the stored app-group id unchanged as `targetId`. No migration, no new entity, no re-keying.**

| Question | Finding |
| --- | --- |
| iOS id format | `String(UUID().uuidString.prefix(8))` — **32 random bits** |
| Android id format | `UUID.randomUUID().toString()` — **122 random bits** |
| Collision detection | **None** on either platform |
| Collision probability (iOS, 20 groups) | ≈ 1 in 23 million — not material by probability |
| Failure mode if it happens | **Silent wrong-target blocking** (or an Android overwrite) — serious |
| Ids stable across upgrade / backup / restore | **Yes** (stored verbatim; iOS group + registration restore together) |
| Deleted + recreated | New id on both platforms |
| Existing ids need to change? | **No** — matching is exact string equality, per device |

**Recommended mitigation (no data change):**
1. `resolveTarget(id)` must return **exactly one** group; 0 → `NOOP_DELETED_TARGET`,
   ≥2 → `NOOP_AMBIGUOUS_TARGET` (refuse + ask the user to delete the duplicate).
2. Optional iOS hardening: retry id generation while the candidate already exists (keeps the 8-char
   format, changes no existing record).

Both are S3/S5 work and are listed as **D-20** and **D-21** in the decision register.
