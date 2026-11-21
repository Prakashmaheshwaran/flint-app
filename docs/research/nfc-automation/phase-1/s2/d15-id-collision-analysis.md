# D-15 condition — app-group ID generation and collision analysis

**Status: analysis + recommendation for approval. No identifier was changed.**

---

## 1. Exact ID-generation implementation (verified in source)

### iOS

`ios-app/Packages/FlintCore/Sources/FlintCore/FlintAppGroup.swift:14`

```swift
public init(
    id: String = String(UUID().uuidString.prefix(8)),   // ← 8 hex characters
    name: String,
    selection: FamilyActivitySelection
)
```

Created in the UI at `Flint/Features/Sessions/SessionViewModel.swift:151` using the **default**
initialiser (no explicit id), then persisted by appending to the array (`:152`):

```swift
groups.append(FlintAppGroup(name: name.isEmpty ? "Group" : name, selection: selection))
store.saveAppGroups(groups)
```

### Android

`android-app/feature/feature-blocklist/.../BlocklistViewModel.kt:274`

```kotlin
id = existing?.id ?: newRuleId(),
```

with `newRuleId: () -> String = { UUID.randomUUID().toString() }` (`:99`) — a **full** UUID v4
string (36 characters).

Persisted by `DataStoreGroupsStore.upsert` (`DataStoreStores.kt:151`):

```kotlin
mutate { current -> current.filterNot { it.id == group.id } + group }   // replace-by-id
```

**Asymmetry:** iOS uses 8 hex characters; Android uses a full UUID. The concern is **iOS-only**.

---

## 2. Do 8 characters mean 32 bits of randomness?

`UUID().uuidString` is `XXXXXXXX-XXXX-4XXX-YXXX-XXXXXXXXXXXX`. The first 8 hex characters are the
high 32 bits of the random node, and for a v4 UUID the version/variant bits live further right (in
the third and fourth groups). So `prefix(8)` is **8 uniformly random hex digits = 32 bits**.

| Platform | Alphabet | Random bits | Space |
| --- | --- | --- | --- |
| iOS (current) | `0-9a-f`, 8 chars | **32** | 4,294,967,296 |
| Android | `0-9a-f` + dashes, 36 chars | **122** | ~5.3 × 10³⁶ |

**Yes — 32 bits**, as suspected.

---

## 3. Is there collision detection?

| Platform | Check | Result |
| --- | --- | --- |
| iOS | any uniqueness check before append? | **None.** `groups.append(...)` is unconditional; the id came from the default initialiser |
| iOS | check at save time? | **None.** `saveAppGroups` writes the array as given |
| Android | check before insert? | **None by id**, but the lookup is by **name**: `existing?.id ?: newRuleId()`. Saving a group whose name already exists **updates** it (reusing the id) instead of creating a duplicate |
| Android | upsert semantics | `filterNot { it.id == group.id } + group` → a colliding id would **silently replace** the existing group |

So: **no id-collision detection on either platform.**

---

## 4. Collision probability (iOS 32-bit)

Birthday approximation `P ≈ n(n−1)/2N` with `N = 2³²`:

| Groups on one device | Probability of at least one collision |
| --- | --- |
| 10 | ≈ 1.0 × 10⁻⁸ (1 in 100 million) |
| 20 | ≈ 4.4 × 10⁻⁸ (1 in 23 million) |
| 50 | ≈ 2.9 × 10⁻⁷ (1 in 3.5 million) |
| 100 | ≈ 1.2 × 10⁻⁶ (1 in 870,000) |
| 1,000 | ≈ 1.2 × 10⁻⁴ (1 in 8,600) |

Realistic usage for a personal focus app is **tens of groups per device**, so the probability is
around **1 in 10–25 million**. That is small — but the consequence is not.

### 4.1 Why the consequence matters more than the probability

Resolution is `loadAppGroups().first(where: { $0.id == id })`. With two groups sharing an id:

- the lookup returns whichever appears **first in the array**;
- a tag registered against the *other* group would silently block the **wrong apps**;
- on Android, `upsert` would silently **overwrite** one group with the other.

That is a silent correctness failure in the exact area the feature touches (what gets blocked), and
it is invisible to the user. Low probability, high severity, cheap mitigation → mitigate.

---

## 5. Stability across upgrades, backups, and restores

| Event | Behaviour | Why |
| --- | --- | --- |
| App upgrade | **Stable** | the id is a field inside the persisted record, not recomputed |
| iOS device/iCloud backup → restore | **Stable** | `flint.appGroups` is App Group `UserDefaults`, included in encrypted backups; the stored string is restored verbatim |
| Android backup | **Not applicable** | `allowBackup="false"`, so there is nothing to restore |
| Reinstall (iOS, no backup) | **Gone** | groups and (future) NFC registrations disappear together |

Because both the group and the registration live in the same store on iOS, they survive or vanish
**together**, so a restore cannot leave a registration pointing at a re-created id.

---

## 6. Do deleted and recreated groups get different identifiers?

| Platform | Scenario | Result |
| --- | --- | --- |
| iOS | delete group, create a new one | new `prefix(8)`; different unless it hits the 1-in-4.29e9 collision |
| Android | delete group, save a new one **with the same name** | the name lookup no longer finds the deleted group → `newRuleId()` → **new UUID** |
| Android | save a group whose name already exists (not deleted) | **updates** the existing group and reuses its id — by design, not a duplicate |
| iOS | create a second group with the same name | allowed; it gets a different id (no name dedupe) |

So "delete and recreate" produces a new id on both platforms. A **renamed** group keeps its id on
both (rename does not change `id`).

---

## 7. Can existing IDs remain unchanged, or is a stronger identifier needed?

**Existing IDs can — and should — remain unchanged.**

Reasons:

1. **Resolution is exact string equality**, per device, against that device's own group list. A
   36-char Android id and an 8-char iOS id never have to agree; registries are local.
2. The id is **opaque data**; nothing parses it, validates its length, or derives anything from it.
3. There is **no cross-device sync or sharing**, so no external system depends on the format.
4. Changing ids would require rewriting group records **and** any registration referencing them — a
   migration with real risk for zero user-visible benefit.

**A stronger identifier is not required. A cheap guard is.**

---

## 8. Recommendation

### 8.1 Keep the id as-is (no migration, no new entity)

`targetId` = the stored `FlintAppGroup.id` / `AppGroup.id` string, byte-for-byte. No re-keying, no
new "routine" entity, no change to existing records.

### 8.2 Add an ambiguity guard at registration and at resolution (recommended, S3/S5)

- `resolveTarget(id)` must return **exactly one** group:
  - **0 matches** → `NOOP_DELETED_TARGET` (honest refusal);
  - **≥2 matches** → refuse as **ambiguous**, show "Two selections share an identifier — delete one, then reassign this tag".
- This neutralises every pre-existing duplicate without touching data, and it also protects against
  the Android `upsert` overwrite path.

### 8.3 Optional iOS hardening (needs your approval; production change)

Two cheap options, both migration-free because matching is exact:

| Option | Change | Cost |
| --- | --- | --- |
| **B (recommended)** | keep 8-char ids, but retry generation while the candidate already exists in the loaded list | ~5 lines in `FlintAppGroup`/its call site; no data change |
| **C** | new iOS groups use 16 hex chars (64 bits); legacy 8-char ids keep working | mixed formats; slightly uglier ids |

Either removes the residual risk entirely. **B is preferred** — it fixes the cause without changing
the shape of stored data.

### 8.4 What I would *not* do

- Not widen Android ids — they are already 122-bit.
- Not migrate iOS ids — no benefit, real risk.
- Not add a new identifier scheme or entity — explicitly prohibited.

---

## 9. Verdict on materiality

| Question | Answer |
| --- | --- |
| Is the collision risk material for shipping? | **No, not by probability** (~1 in 10–25 million at realistic sizes) |
| Is the failure mode acceptable if it happens? | **No** — silent wrong-target blocking |
| Is mitigation cheap and migration-free? | **Yes** — ambiguity guard (§8.2), optional retry (§8.3 B) |
| Do existing ids need to change? | **No** |

**Recommendation: approve the app-group id unchanged, and add the ambiguity guard in S3/S5; approve
option B if you want the root cause closed.**

---

## 10. What was not done

No identifier was modified, no group record touched, no migration written, no production code
changed. This is analysis only.
