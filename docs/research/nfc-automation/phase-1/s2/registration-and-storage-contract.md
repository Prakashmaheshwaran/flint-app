# S2 — Registration and local-storage contract

**Status:** contract only. No production storage code. Nothing is frozen.

---

## 1. Record model

```
Registration {
  tokenHex        : String     // primary key, 32 lowercase hex (canonical form of the 16-byte token)
  alias           : String     // 1..64 Unicode code points, trimmed, no control characters
  targetId        : String     // OPAQUE. Interpreted by the platform adapter, never by the contract
  enabled         : Boolean    // user can disable a mapping without deleting it
  createdAtEpochMs: Int64      // wall clock at registration; display only, never used for ordering logic
  uidHintHex      : String?    // optional, 0..7 bytes hex. NON-SECRET. Never used for lookup
  schemaVersion   : Int        // 1
}
```

### 1.1 Why `targetId` is opaque

The contract must not invent Flint's rule taxonomy (that is product work and is **D-15**). It stores
an opaque identifier for "the thing this tag starts" and delegates resolution to each platform:

| Platform | `targetId` resolves to |
| --- | --- |
| Android | a session descriptor the adapter turns into a `BlockRule` with `session-` prefix |
| iOS | a `FlintSessionRequest`-shaped value passed to the existing start path |

If `targetId` cannot be resolved at tap time → `NOOP_DELETED_TARGET` (honest refusal, never a partial
execution). This keeps the fingerprint of the engine entirely on the platform side.

### 1.2 Why `uidHintHex` exists and what it must never do

- Written once at registration from the tag UID **if the platform exposes it** (iOS `NDEF`-only
  entitlement does not).
- Used **only** to help a re-registration flow notice "this looks like a sticker you already
  registered".
- **Never** a lookup key, **never** an authenticity check, **never** logged at info level.
- Absence is normal and must not degrade behaviour.

---

## 2. Validation rules (executable in `FlintNfcContract.validate`)

| Field | Rule | Error |
| --- | --- | --- |
| `schemaVersion` | must equal `1` | `SCHEMA_UNSUPPORTED` |
| `tokenHex` | 32 lowercase hex after canonicalisation; not all-zero | `TOKEN_INVALID` |
| `alias` | non-empty after trim; ≤64 code points; no chars `< 0x20` or `0x7F` | `ALIAS_EMPTY` / `ALIAS_TOO_LONG` / `ALIAS_CONTROL_CHARS` |
| `targetId` | non-empty after trim | `TARGET_EMPTY` |
| `uidHintHex` | null, or even-length hex of 1..7 bytes | `UID_HINT_INVALID` |

Control characters are rejected in `alias` because the alias is rendered in UI and written to logs on
some paths; allowing `\n`/`\t` invites log injection and layout breakage. (This rule already caught a
bad fixture during test authoring — see `test-report.md` note on R-22.)

---

## 3. Operations

| Operation | Semantics | Failure |
| --- | --- | --- |
| `add(record)` | Insert new mapping | `DUPLICATE_TOKEN` if the token already exists; `INVALID_RECORD` if validation fails |
| `get(tokenHex)` | Lookup by canonical token | returns null |
| `setEnabled(tokenHex, bool)` | Toggle without deleting | `NOT_FOUND` |
| `reassign(tokenHex, record)` | Replace the mapping for the **same** token | `NOT_FOUND` / `INVALID_RECORD` |
| `remove(tokenHex)` | Delete mapping; token becomes inert | false if absent |
| `all()` | List for the management screen | — |

**Duplicate registration is never a silent overwrite.** `add` refuses; the UI must offer
"reassign the existing tag" explicitly. (`C-06`.)

**Reassignment never rewrites the tag.** The token stays; only the local mapping changes. This is why
configuration is not stored on the tag.

---

## 4. Storage contract

The contract deliberately says nothing about *how* bytes reach disk; it defines the wire form so both
platforms store identical data and can be tested identically.

### 4.1 Wire form (reference; used by the conformance suite)

```
FLINT-NFC-REGISTRY\t1
<tokenHex>\t<base64url(alias)>\t<base64url(targetId)>\t<0|1>\t<createdAtMs>\t<uidHintHex|"">\t<schemaVersion>
```

- Deterministic: records sorted by `tokenHex`.
- Free-text fields are base64url-encoded so `|`, tabs and newlines inside an alias cannot corrupt the
  record (verified by R-20a/R-22/R-22b).
- Header carries the registry format version, independent of the record `schemaVersion`.
- Unknown record `schemaVersion` → **reject the whole load**, do not partially import (`F-03`).

### 4.2 Platform placement (proposal, not implemented)

| Platform | Location | Notes |
| --- | --- | --- |
| Android | `core-datastore`, a dedicated preferences key (e.g. `flint.nfc.tags.v1`) | DataStore already owns durable local state; `allowBackup=false` already set |
| iOS | App Group `UserDefaults`, key `flint.nfc.tags` | alongside `flint.rules`, `flint.limits`, `flint.openLimit.rules` |

Not implemented in S2; the exact key name is **D-17**.

### 4.3 Privacy

The stored set reveals *which tags exist and what they start*, locally only. Nothing leaves the
device: the Android release build has no `INTERNET` permission, and iOS has no backend. Token values
must never appear in focus history, logs, or crash reports.

---

## 5. Lifecycle and failure semantics

| Situation | Behaviour |
| --- | --- |
| App data cleared / reinstall | Registry empty; every sticker becomes `NOOP_UNKNOWN`; re-registration works |
| App update | Registry read by `schemaVersion`; v1 stays v1 |
| Registry record corrupt | Reject the whole record set on load, surface an honest "tags unavailable" state — do **not** partially import and do **not** silently drop to an empty registry that looks like "no tags" |
| Duplicate token | Refused at add; explicit reassign path only |
| Two devices | Independent registries by design; the same sticker on a second device is simply unregistered there |
| Tag reassigned | Mapping replaced; token unchanged; no tag rewrite |
| Mapping disabled | `NOOP_DISABLED`; history unchanged |

---

## 6. Explicit boundary: identity, not authentication

The registry proves only: *"this 16-byte value was registered on this device by its owner."*
It does not prove the tag presented is the physical object originally scanned. A copied sticker
presents the same token and will resolve to the same mapping. That is accepted and documented;
mitigation is impact tiering and confirmation for high-impact targets, never cryptographic claims.

---

## 7. Not done in S2

- No DataStore or UserDefaults code.
- No UI.
- No migration (there is no v0 data).
- No decision on the storage key name (**D-17**).
- No decision on what `targetId` actually references (**D-15**).
