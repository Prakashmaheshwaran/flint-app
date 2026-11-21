# D-20 / D-21 — Approved design (ambiguity guard + ID allocation)

**Status: APPROVED. Recorded here for implementation in the planned Phase 1 stages.**
**No production code was written, and S1/S3/S4/S5/S6/S7 have not started.**

---

## 1. D-20 — Mandatory ambiguity guard

### 1.1 Normative rules

| Matches for `targetId` | Result |
| --- | --- |
| **Exactly 1** | resolve normally (`EXECUTE`, subject to the remaining checks) |
| **0** | `NOOP_DELETED_TARGET` |
| **>1** | `NOOP_AMBIGUOUS_TARGET` |

Hard requirements:

1. **Never select the first matching group** when ids are duplicated. Resolution is
   count-based, not find-first.
2. **Never fall back to the current or live selection.** There is deliberately no fallback
   parameter in the resolver signature — a tag that cannot resolve to exactly one group must
   refuse rather than block a different set of apps.
3. The check runs in **three places**: tag registration, tag reassignment, and target resolution.
4. Ambiguity **outranks** debounce and session state, so the user gets the useful reason.
5. Matching is **exact string equality** — no prefix, no case folding.

### 1.2 Decision order (resolution)

```
1 malformed payload        -> REJECT_MALFORMED
2 unknown token            -> NOOP_UNKNOWN
3 registration disabled    -> NOOP_DISABLED
4 target matches 0         -> NOOP_DELETED_TARGET
5 target matches >1        -> NOOP_AMBIGUOUS_TARGET
6 within debounce window   -> NOOP_DEBOUNCED
7 session already active   -> NOOP_SESSION_ACTIVE
8 otherwise                -> EXECUTE
```

### 1.3 Recovery path (user-facing)

| State | Copy | Action |
| --- | --- | --- |
| Ambiguous | "Two selections share an identifier, so this tag can't run safely." | Delete the duplicate selection, then retry; or reassign the tag |
| Deleted target | "This tag points to a selection that no longer exists." | Reassign or remove the tag |
| Empty selection | "This tag's selection has no apps." | Edit the selection or reassign |

Registration and reassignment **refuse up front** with the same explanation instead of saving a
mapping that can never resolve.

### 1.4 Where it will be implemented (S3 / S5, not now)

| Layer | Android (`S3`) | iOS (`S5`) |
| --- | --- | --- |
| Registration gate | `NfcTagRegistration` validation | `FlintNfcRegistry` insert |
| Reassignment gate | same | same |
| Resolution | `NfcResolution` / `NfcViewModel` | `FlintNfcResolver` |
| Group enumeration | `GroupsStore.groups` (`List<AppGroup>`) | `FlintGroupStore.loadAppGroups()` |

Both must pass the **full list** of ids to the matcher — passing a first-match lookup would defeat
the guard.

---

## 2. D-21 — iOS ID collision retry

### 2.1 Normative rules

1. Keep the **existing eight-character format** (`String(UUID().uuidString.prefix(8))`).
2. When generating a **new** app-group id: check the candidate against **all existing** group ids.
3. On collision, **retry generation**; do not reuse, do not overwrite.
4. **Never overwrite an existing group** — creation appends; it does not upsert by id.
5. The generator is **injectable** so collision behaviour is deterministic in tests.
6. **Preserve all existing ids and stored registrations.** No migration, no re-keying.
7. Exhaustion (pathological) must be an explicit failure, never a silent overwrite.

### 2.2 Shape

```
allocateGroupId(existingIds, idSource, maxAttempts):
    repeat maxAttempts:
        candidate = idSource.next()
        if candidate is null: continue
        if candidate not in existingIds: return candidate
    throw AllocationExhausted
```

`existingIds` is read-only to the allocator; it never mutates the set or the stored groups.

### 2.3 Where it will be implemented (S5, not now)

`FlintAppGroup.init` / the group-creation call site in `SessionView` — the default-argument
generator is replaced by an allocator that receives the currently loaded ids. The injected source
remains `UUID().uuidString.prefix(8)` in production.

---

## 3. Tests delivered (contract harness, executed)

Added to the isolated conformance suites — **not** to any app module.

### 3.1 D-20 — ambiguity (`AMB-01 … AMB-14`)

| ID | Assertion |
| --- | --- |
| AMB-01 | exactly one match executes |
| AMB-02 | zero matches → deleted target |
| AMB-03/04 | two and three matches → ambiguous |
| **AMB-05** | **ambiguous is refused even though the first match would be usable** |
| AMB-06 | ambiguity reported before debounce |
| AMB-07 | ambiguity reported before session-active |
| AMB-08/09/10 | registration gate: missing / accepted / duplicate |
| AMB-11 | reassignment uses the same gate |
| **AMB-12** | **no duplicate arrangement (2–5 copies) can ever execute** |
| AMB-13/14 | prefix and case variants are not matches |

### 3.2 D-21 — id allocation (`IDGEN-01 … IDGEN-10`)

| ID | Assertion |
| --- | --- |
| IDGEN-01 | free candidate returned immediately |
| IDGEN-02 | collision triggers retry |
| IDGEN-03 | retry stops at the first free candidate |
| IDGEN-04 | existing id set is unchanged |
| IDGEN-05 | allocated id is not in the existing set |
| IDGEN-06/07 | eight-hex format preserved and recognised |
| IDGEN-08 | exhaustion throws (no silent overwrite) |
| IDGEN-09 | null candidate skipped |
| IDGEN-10 | allocation is deterministic for the same sequence |

### 3.3 Results

| Suite | Result |
| --- | --- |
| **Java** (reference) | **194 / 194 passed** — includes AMB-01…14 and IDGEN-01…10 |
| **Kotlin** (conformance port) | **87 / 87 passed** — includes AMB-01…05, 08, 10, 12, 13 and IDGEN-01, 02, 05, 06, 08 |
| Swift | **NOT RUN** — no toolchain; these cases will be added to the macOS package in S5 |

Java and Kotlin agree on every shared ambiguity and allocation case.

---

## 4. D-22 — rejected (recorded)

Migrating existing app-group ids to a stronger format is **rejected**. No migration, no re-keying.
Existing ids remain exactly as stored; resolution is exact-match per device.

---

## 5. What this document does *not* do

- No production implementation (S3/S5 work).
- No change to `FlintAppGroup`, `BlocklistViewModel`, or any app file.
- No migration, no schema change, no storage change.
- D-14 remains unresolved (no privacy owner assigned).
- Swift conformance remains **NOT RUN** until XCTest executes on macOS.
