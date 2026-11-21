# D-17 — Storage design proposal

**Status: proposal for approval. No production storage changed.**

---

## 1. Existing conventions (verified)

### Android

- Single Preferences DataStore; keys are `stringPreferencesKey` in snake_case with a `_v1` suffix:
  `block_rules_v1`, `app_groups_v1`, `time_limits_v1`, `open_limits_v1`, `editor_commitments_v1`,
  `harder_wait_ledger_v1`, `open_credit_state_v1`, `focus_exemptions_v1`, …
  (`core-datastore/.../DataStoreStores.kt`, `DataStoreEditorCommitments.kt`, `HarderWaitStore.kt`,
  `OpenCreditStore.kt`).
- Values are custom **line-oriented encoded strings** (`PrefsCodec` / `StrictPrefsCodec`), e.g.
  `encodeGroups` writes `id|name|apps|domains` with escaping — **not** JSON.
- Readiness is modelled explicitly: `StorageState.Loading` / `Ready(value)` / `Unavailable(reason)`,
  and `groupsState` exposes it. Corrupt data becomes `Unavailable`, not an empty list.
- `allowBackup="false"` and no `INTERNET` permission (release).

### iOS

- App Group `UserDefaults`, **dot-namespaced** keys: `flint.sessions`, `flint.appGroups`,
  `flint.rules`, `flint.limits`, `flint.openLimit.rules`, `flint.selection`
  (`FlintGroupStore.StoreKey`).
- Values are `JSONEncoder`-encoded `Codable` arrays/structs.
- Keys are enumerated in maintenance paths: `FlintRuleInitialization.swift:35` and
  `FlintEmergencyPassScope` (both list the app's keys explicitly).

---

## 2. Proposed design

| Aspect | Android | iOS |
| --- | --- | --- |
| Mechanism | **existing** Preferences DataStore | **existing** App Group `UserDefaults` |
| Key | `stringPreferencesKey("nfc_tags_v1")` | `"flint.nfc.tags"` |
| Encoding | line-oriented, matching `PrefsCodec` conventions (escaped fields) | JSON array of the same record |
| Record | `tokenHex, alias, targetKind, targetId, durationMinutes, breakLevel, enabled, createdAtMs, uidHintHex?, schemaVersion` | identical fields |
| Uniqueness | token is the map key | token is the array key |
| New DB / dependency | **none** | **none** |

Keys follow each platform's existing naming style rather than inventing a new convention
(`_v1` snake_case on Android; `flint.` dotted on iOS) — the same record, two idiomatic spellings.

### 2.1 Why not reuse an existing key

`block_rules_v1` / `flint.rules` hold **engine** data with different lifetimes and validation. Mixing
NFC registrations into them would couple a UI-level mapping to the protection path and risk the
engine's invariants. A separate key keeps the blast radius at zero: deleting the NFC key cannot
affect any rule.

### 2.2 Why not a Room database

Room is listed in the version catalog but **unused** in app code (`PROJECT_CONTEXT.md`). Adding a
database for a handful of small records would introduce a schema/migration surface for no benefit.

---

## 3. Schema versioning

| Level | Value | Rule |
| --- | --- | --- |
| Storage key | `nfc_tags_v1` / `flint.nfc.tags` | changes **only** for a breaking container change |
| Record | `schemaVersion: Int` | additive field changes keep the key; readers reject unknown versions |
| Registry header (contract wire form) | `FLINT-NFC-REGISTRY\t1` | format marker for the reference codec |

A future **breaking** change adds `nfc_tags_v2` and reads v1 for a one-time migration, mirroring how
`temporary_access_v2` coexists with earlier forms in the codebase.

---

## 4. Migration behaviour

- **Today: none.** No NFC data has ever shipped, so there is nothing to migrate.
- On first run after implementation: key absent → empty registry (not an error).
- Future: additive fields decode with defaults; unknown `schemaVersion` → see §5.

---

## 5. Corrupt-data behaviour (must not silently become "no tags")

| Situation | Behaviour |
| --- | --- |
| Key absent | Empty registry (`Ready(empty)`) — legitimate first run |
| Decode throws | `Unavailable("corrupt")`; **keep the bytes**; UI shows "NFC tags are unavailable" |
| Record with unknown `schemaVersion` | **Reject the whole load** (`Unavailable("unsupported_schema")`), keep bytes |
| Record fails field validation | Reject the whole load, keep bytes |
| Partial/truncated write | Detectable via the record-level structure; reject the load rather than import a fragment |

**Never overwrite corrupt data automatically.** Writing only happens on an explicit user action, and
only after a successful load — otherwise one bad read would destroy every registration.

This mirrors the existing `StorageState.Unavailable` pattern: *"a known coverage gap must be
reported, not hidden by an empty success"*.

---

## 6. Duplicate-registration behaviour

- The token is the unique key. `add` returns `DUPLICATE_TOKEN` rather than overwriting.
- Reassignment of an existing tag is an explicit operation that replaces the mapping for the **same**
  token; it never creates a second record.
- Two records with the same token cannot exist by construction (map key / array replaced by key).
- A duplicate **tag** (same physical sticker scanned twice) is naturally the same token → offered as
  "this sticker is already registered as *Bedroom Sleep* — reassign?".

---

## 7. Local-only guarantee

- No network path: the Android release build has **no `INTERNET` permission**; iOS has no backend.
- Registration data never enters focus history, logs, or crash reports (token and alias are excluded).
- Nothing is shared between devices; two devices have independent registries.

---

## 8. Backup / restore implications

| Platform | Behaviour | Consequence |
| --- | --- | --- |
| Android | `android:allowBackup="false"` → **not** backed up | Registrations are lost on reinstall; stickers become unregistered. Consistent with the rest of Flint's state |
| iOS | App Group `UserDefaults` **is** included in encrypted device/iCloud backups | Registrations may restore; the referenced `FlintAppGroup` restores too, but Family Activity tokens can be stale after restore → resolve-and-refuse rather than start a wrong session |
| iOS privacy note | A restored backup contains **aliases** (e.g. "Bedroom Sleep") | Mild: reveals intent to someone who can decrypt the backup. Tokens are non-secret; alias is user-chosen |

Recommendation (for the privacy owner, D-14): document that NFC registrations are local, that iOS
backups include them, and that removal is user-initiated.

---

## 9. Integration points that must be updated when implemented (not now)

| File | Why |
| --- | --- |
| `FlintRuleInitialization.swift:35` | its key list enumerates App Group keys |
| `FlintEmergencyPassScope.swift` | enumerates keys to inspect/clear |
| Android `DataStoreStores.kt` | add the key beside `APP_GROUPS` |
| Android `StrictPrefsCodec` / `PrefsCodec` | encode/decode the new record |

**None of these were modified.**

---

## 10. Open questions for you

| # | Question |
| --- | --- |
| S-1 | Confirm the key spellings `nfc_tags_v1` (Android) and `flint.nfc.tags` (iOS) |
| S-2 | Confirm "reject whole load, keep bytes" over "skip bad records" — I recommend reject-all, because a partially imported registry could silently unbind stickers |
| S-3 | Confirm the record fields proposed in `d15-target-model-investigation.md` §4 (schema 2) |
