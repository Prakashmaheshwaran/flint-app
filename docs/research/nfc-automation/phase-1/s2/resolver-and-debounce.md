# S2 — Resolver and debounce contract

**Status:** contract only. Executable reference: `nfc-contract/java/FlintNfcContract.java`.

---

## 1. Inputs and outputs

```
resolve(payloadBytes, registry, targetLookup, sessionActive, debounce, nowMs) → Resolution
```

| Input | Meaning |
| --- | --- |
| `payloadBytes` | raw 19-byte NDEF payload from the tag (untrusted) |
| `registry` | local token → registration map |
| `targetLookup` | platform-supplied: does this `targetId` still exist? |
| `sessionActive` | platform-supplied: is a focus session already running? |
| `debounce` | per-token last-tap state (in-memory) |
| `nowMs` | injected clock (monotonic; never wall-clock for windows) |

| Output | Meaning |
| --- | --- |
| `EXECUTE(targetId)` | start the mapped target through the existing engine |
| `NOOP_UNKNOWN` | token absent from registry |
| `NOOP_DISABLED` | registration exists but disabled |
| `NOOP_DELETED_TARGET` | mapping points at something that no longer exists |
| `NOOP_DEBOUNCED` | repeat tap inside the window |
| `NOOP_SESSION_ACTIVE` | would duplicate a running session |
| `REJECT_MALFORMED(reason)` | payload invalid; nothing was read as a token |

`Resolution` is a **value**, never an exception.

---

## 2. Decision order (stable, normative)

Evaluated top-to-bottom; the first match wins and later checks are **not** performed.

| # | Check | Result | State change |
| --- | --- | --- | --- |
| 1 | payload null / wrong length / bad version / all-zero token / bad CRC | `REJECT_MALFORMED` | **none** |
| 2 | token not in registry | `NOOP_UNKNOWN` | **none** |
| 3 | registration `enabled == false` | `NOOP_DISABLED` | none |
| 4 | `targetLookup` says target is gone | `NOOP_DELETED_TARGET` | none |
| 5 | last tap for this token within window | `NOOP_DEBOUNCED` | none (does **not** extend the window) |
| 6 | a session is already running | `NOOP_SESSION_ACTIVE` | none |
| 7 | otherwise | `EXECUTE` | record tap time |

### 2.1 Why this order

- **Validation first.** Garbage must never touch state — otherwise a burst of noise could suppress a
  real tap, or a malformed payload could be mistaken for a registered one.
- **Unknown before enabled/debounce.** An unregistered tag must never influence any timing state.
- **State before debounce.** A disabled or deleted mapping should report the *useful* reason rather
  than hiding it behind `NOOP_DEBOUNCED`.
- **Debounce before session/execute.** Duplicate-suppression is the last gate before a side effect.
- **Session-active after debounce** so a second tap after the window still reports the honest reason.

Evidence: X-01…X-15, including ordering tests X-12/X-13/X-14.

---

## 3. Debounce rules

| Property | Value |
| --- | --- |
| Window | **2000 ms** — **D-08 provisionally approved** |
| Scope | **per token** — tag A's window never suppresses tag B |
| Clock | injected **monotonic** milliseconds (never wall clock) |
| State | in-memory only, per process |
| On suppress | **do not** update the timestamp (no sliding extension) |
| On malformed/unknown | no state written |
| Reset | process restart; `clear()` for tests |
| Configurability | constructor parameter; **must stay configurable until usability testing** |

### 3.1 Why in-memory is sufficient

A restart only happens when the app process died, and a tag tap requires the app in the foreground
regardless. Duplicate protection across restarts is provided by the **engine**, not the debounce:
`startSessionIfIdle` is atomic and refuses a second session. Debounce is a UX guard against physical
bounce; idempotency is the correctness guard.

### 3.2 Not persisted — deliberately

Persisting last-tap times would create a durable side effect for an action that never happened
(a rejected tap), and would need its own schema/migration. The engine already provides the
cross-restart guarantee.

### 3.3 Boundary verification (D-08 requirement) — executed

Anchor tap at `t = 0`; window 2000 ms:

| Time | Expected | Observed | Test |
| --- | --- | --- | --- |
| 0 | EXECUTE | EXECUTE | DEBB-01 |
| **1999** | suppressed | `NOOP_DEBOUNCED` | DEBB-02 |
| **2000** | executes (expiry is inclusive) | EXECUTE | DEBB-03 |
| **2001** | executes | EXECUTE | DEBB-04 |

Additional required properties:

| Property | Observed | Test |
| --- | --- | --- |
| Suppression does **not** slide the window (tap at 1999 then 2001 → executes) | PASS | DEBB-05 |
| Window is internally configurable (5000 ms: 4999 suppressed, 5000 executes) | PASS | DEBB-06 / DEBB-07 |
| Zero window never suppresses | PASS | DEBB-08 |
| A backwards clock cannot unlock a duplicate (`10000` then `9000` → suppressed) | PASS | DEBB-09 |
| A later legitimate tap executes again | PASS | DEBB-03/04/05 |

All nine boundary tests pass in the executed suite (see `signoff-verification.md`).

---

## 4. Worked examples

| Scenario | Payload | Registry | Session | Now | Result |
| --- | --- | --- | --- | --- | --- |
| Happy path | valid, token A | A→rule-1 enabled | none | 0 | `EXECUTE(rule-1)` |
| Foreign sticker | valid, token B | only A | none | 5000 | `NOOP_UNKNOWN` |
| Second tap | A | A enabled | none | 500 | `NOOP_DEBOUNCED` |
| After window | A | A enabled | none | 2100 | `EXECUTE` |
| Two stickers | A then B | both | none | 300 | both `EXECUTE` |
| Disabled | A | A disabled | none | 0 | `NOOP_DISABLED` |
| Deleted rule | A | A→rule-gone | none | 0 | `NOOP_DELETED_TARGET` |
| Mid-session | A | A enabled | yes | 0 | `NOOP_SESSION_ACTIVE` |
| Corrupted tag | bad CRC | A enabled | none | 0 | `REJECT_MALFORMED(bad_crc)` |
| Noise then real tap | garbage, then A | A enabled | none | 0,100 | malformed, then `EXECUTE` |

All ten are asserted in the conformance suite.

---

## 5. Platform mapping

| Contract concept | Android (future) | iOS (future) |
| --- | --- | --- |
| `payloadBytes` | `NdefRecord.payload` where `toMimeType() == application/x-flint-nfc` | same, from `NFCNDEFMessage.records` |
| `registry` | `NfcTagStore` over DataStore | `FlintNfcRegistry` over App Group defaults |
| `targetLookup` | `BlockRulesStore` / rule projection | `FlintGroupStore` selection lookup |
| `sessionActive` | `activeTimerSessions(...)` / `ActiveRulesHolder` | `FlintSessionController` active-session state |
| `nowMs` | `SystemClock.elapsedRealtime()` | `DispatchTime` / `ContinuousClock` |
| `EXECUTE` | `EditorCommitmentStore.commitTimer(...)` → `startSessionIfIdle` | `FlintShortcutsRunner` → `startBlockNow(source:.nfc, origin:.automation)` |

**The resolver never starts anything itself.** It returns a decision; the platform adapter performs
the start through the pre-existing engine path. This is the structural guarantee against a second
rules engine.

---

## 6. Start-only invariant

There is no `STOP`, `DISABLE`, or `DOWNGRADE` decision in the enum, and there must never be one in
v1. A resolver that cannot express "stop" cannot accidentally stop. This is enforced by the type,
not by review discipline.

---

## 7. Threading and re-entrancy (platform guidance, not contract)

- Android `ReaderCallback.onTagDiscovered` runs on a binder thread → move to a coroutine/`Dispatchers.IO`
  before touching the store; never block the callback.
- iOS `NFCNDEFReaderSessionDelegate` callbacks arrive on a session queue → hop to the main actor before
  UI.
- Both must be safe if a second tag arrives while the first is still resolving: the debounce map and
  the engine's atomic start cover this, but adapters should still serialize.

---

## 8. Not covered by S2

- The actual `targetId` resolution semantics (**D-15**).
- Whether `sessionActive` should consider paused/queued sessions — a platform-specific question for S3/S5.
- Persisting debounce state (deliberately not).
