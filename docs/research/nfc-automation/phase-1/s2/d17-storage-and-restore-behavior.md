# D-17 — Storage approval and restore behaviour

**Status: storage locations APPROVED.** This document records the approved design plus the restore,
corruption and recovery behaviour required by the approval. **No storage code was written.**

---

## 1. Approved locations

| Platform | Key | Mechanism |
| --- | --- | --- |
| Android | `stringPreferencesKey("nfc_tags_v1")` | existing Preferences DataStore |
| iOS | `"flint.nfc.tags"` | existing App Group `UserDefaults` |

Constraints confirmed as met by the design:

| Requirement | How |
| --- | --- |
| Reuse existing persistence | Preferences DataStore (Android) / App Group `UserDefaults` (iOS) — nothing new |
| Separate from blocking rules | a dedicated key, distinct from `block_rules_v1` / `flint.rules` |
| No new database or dependency | no Room, no SPM package, no Gradle dependency |
| Reject entire load on corruption | see §3 |
| Preserve original bytes on load failure | see §3 |
| Never partially import | all-or-nothing decode |
| Never auto-overwrite after a decode failure | writes only on explicit user action, only after a successful load |
| Explicit user recovery | see §5 |
| Backup restore cannot launch a wrong target | see §4 |

---

## 2. Load / save contract

```
load():
  key absent        → Ready(empty)              // legitimate first run
  decode succeeds   → Ready(records)
  decode fails      → Unavailable("corrupt")    // bytes left untouched
  unknown schema    → Unavailable("unsupported") // bytes left untouched

save(records):
  precondition      → last load was Ready        // refuse to save over an Unavailable state
  write atomically  → whole blob, never per-record
```

Android maps these onto the existing `StorageState.Loading/Ready/Unavailable` pattern
(`groupsState`/`blocksState` already do this). iOS maps them onto its existing
"decode-or-report" behaviour for `flint.rules`/`flint.limits`.

---

## 3. Corruption behaviour (explicit)

| Situation | Result | Bytes |
| --- | --- | --- |
| Empty key | `Ready([])` | — |
| Truncated / malformed blob | `Unavailable(corrupt)` | **preserved** |
| Record fails validation (bad token, empty alias, bad duration) | `Unavailable(corrupt)` — whole load rejected | **preserved** |
| `schemaVersion` newer than supported | `Unavailable(unsupported_schema)` | **preserved** |
| Duplicate token inside the blob | `Unavailable(corrupt)` | **preserved** |

**Why reject-all rather than skip-bad-records:** a partial import can silently *unbind* stickers
(the user sees "no tags" for a sticker that exists) or *rebind* one to a neighbouring record. A
visible, recoverable error is strictly better than a quiet, wrong registry.

**Never overwrite:** the app must not "repair" by writing an empty registry on read failure. One bad
read would otherwise destroy every registration.

---

## 4. Backup / restore behaviour (iOS), including the deleted-group case

### 4.1 What restores

`flint.nfc.tags` **and** `flint.appGroups` both live in App Group `UserDefaults` and are included in
encrypted device/iCloud backups. They are restored **together**, so a registration's `targetId`
normally still resolves after a restore.

### 4.2 The two ways it can still go wrong

| Case | Detection | Behaviour |
| --- | --- | --- |
| **Group was deleted** before the backup (or the user deleted it after restore) | `resolveTarget(id)` returns **0** matches | `NOOP_DELETED_TARGET` — refuse, never fall back to the live selection |
| **Ambiguous id** (pre-existing duplicate) | `resolveTarget(id)` returns **≥2** matches | `NOOP_AMBIGUOUS_TARGET` — refuse and ask the user to delete the duplicate |
| **Restored but tokens stale** | Group resolves, but `FamilyActivitySelection` contains tokens the system no longer honours (Apple tokens are device/account-bound) | Resolve to an **empty effective selection** → refuse with "Re-select apps for this tag" |

**Critical rule:** a restored or broken tag must **never** silently fall back to
`loadSelection()` (the live global selection). Shortcuts does that as a convenience; for NFC it would
mean a sticker silently blocking a completely different set of apps. Refusal is correct.

### 4.3 Android

`allowBackup="false"` → no restore path. Reinstall yields an empty registry; stickers become
`NOOP_UNKNOWN` until re-registered. This is consistent with the rest of Flint's local state.

---

## 5. Explicit user recovery

| State | What the user sees | What they can do |
| --- | --- | --- |
| `Unavailable(corrupt)` | "NFC tags couldn't be loaded." Nothing is deleted. | **Retry**, or **Reset NFC tags** (a confirmed, destructive action that clears only `nfc_tags_v1` / `flint.nfc.tags`; rules and groups untouched) |
| Tag points at a deleted group | "This tag points to a selection that no longer exists." | **Reassign** to an existing group, or **Remove** the tag |
| Ambiguous target | "Two selections share an identifier." | **Delete one duplicate group**, then retry |
| Stale selection after restore | "Re-select apps for this tag." | Open the group and re-pick, or reassign |
| Group emptied | "This tag's selection has no apps." | Edit the group or reassign |

Every recovery action is **user-initiated**; none is automatic.

---

## 6. Migration

- **Today: none.** No NFC data has ever shipped.
- Future additive fields: decode with defaults, keep `schemaVersion`.
- Future breaking change: add `nfc_tags_v2` / `flint.nfc.tags.v2`, read v1 once, write v2, keep v1
  until a successful v2 write (so a failed migration cannot lose data).

---

## 7. Privacy consequence of restore (for D-14)

An iOS backup contains **tag aliases** (e.g. "Bedroom Sleep"). Someone able to decrypt the backup can
see that the device has such tags. Tokens are opaque and non-secret; aliases are user-chosen. This
must be stated in the privacy text once an owner is assigned.

---

## 8. Still requiring your approval

| # | Item |
| --- | --- |
| S-1 | **Reject-whole-load** semantics (vs skip-bad-records) — recommended and documented above |
| S-2 | The **"Reset NFC tags"** destructive recovery action wording |
| S-3 | Android `_v1` / iOS dotted key spellings as implemented |

No storage code, key, or migration was written.
