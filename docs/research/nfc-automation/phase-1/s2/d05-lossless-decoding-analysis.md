# D-05 — Unknown-value preservation analysis (lossless decoding)

**Status:** analysis + proposal + executed model tests. **No production code changed.**
**Both findings below change the earlier framing**, so they are stated first.

---

## 1. Finding A — the naive mapping IS lossy

Mapping a future value to `.unknown` and re-encoding **loses the original string**. Proven in the
executed suite:

| Test | Assertion | Result |
| --- | --- | --- |
| L-02 | `"gesture_2027"` decoded naively re-encodes as `"unknown"` | **PASS (loss confirmed)** |
| L-03 | therefore `isLossless() == false` | PASS |
| L-04 | with preservation enabled, the same input re-encodes as `"gesture_2027"` | PASS |
| L-05 | preserving decode round-trips byte-identically | PASS |
| L-01/L-08 | every **known** value is lossless either way | PASS |
| L-09 | future values map only to `"unknown"`, never to a known value | PASS |
| L-10 | preserving decode leaves known values untouched | PASS |
| L-06/L-07 | malformed / non-string never decode (fail closed) | PASS |

So the question in your instruction ("determine whether mapping an unknown source to `.unknown` and
re-encoding loses the original serialized value") is answered **yes**, with evidence.

## 2. Finding B — the downgrade scenario is much narrower than previously stated

Earlier documents implied the tolerant decoder protects users who *downgrade* to an older Flint.
That is **only partly true and needs correcting**:

- A build that has already shipped **cannot be changed**. If a shipped build lacks `case nfc`, it will
  throw on `"nfc"` regardless of anything we write now.
- **Flint's NFC feature has never shipped.** `PROJECT_CONTEXT.md` records no public store
  publication; the only public artifact is a historical Android debug APK. Therefore **no build in
  the field lacks the `nfc` case**, and the downgrade exposure for *this* change is **zero in
  practice**.
- The tolerant decoder's real value is **forward** protection: a build with `nfc` reading a value
  introduced by a *later* build (e.g. `"gesture_2027"`).
- iOS app downgrade is not a normal user path (the App Store only moves forward); fork/checkout
  downgrades are developer scenarios.

**Consequence:** the tolerant decoder is still worth having — it is cheap and prevents a future
value from throwing and silently dropping durable protection state — but it should not be justified
by a downgrade story that cannot happen in the field today.

---

## 3. Requirement-by-requirement answer

| Your requirement | Status | Evidence / plan |
| --- | --- | --- |
| 1. Decode known source values normally | ✅ model-verified | D-01…D-04, L-01, L-08 |
| 2. Handle well-formed unknown future values safely | ✅ model-verified | D-05, L-02…L-05 |
| 3. Determine whether naive mapping loses the original | ✅ **yes, it does** | L-02/L-03 |
| 4. If lossy, evaluate preserving the raw value | ✅ options below, recommendation made | §4 |
| 5. Keep malformed serialized data fail-closed | ✅ model-verified | D-06…D-12, L-06, L-07 |
| 6. Prove no unknown source can grant authorization / weaken protection / bypass confirmation | ✅ **structure-level proof** | §5 |
| 7. Old/new build compatibility, round trips, protection-state preservation | ⚠️ model-only; XCTest **NOT RUN** | §6 |

---

## 4. Options for lossless representation

| Option | Mechanism | Lossless | Cost | Verdict |
| --- | --- | --- | --- | --- |
| **O1 — naive** | unknown → `.unknown`, re-encode writes `"unknown"` | ❌ | zero | Simple but destroys provenance permanently after the first write |
| **O2 — preserve raw (recommended)** | add an **optional** `sourceWire: String?` to `Generation` and `PreviousApplication`; encode uses `sourceWire ?? source.rawValue`; decode sets both | ✅ | two additive optional fields; no migration (nil for all existing data) | **Recommend** if provenance fidelity matters |
| **O3 — enum with associated value** | `.unknown(String)` | ✅ | removes the `String` raw type; ripples through every call site and the wire encoder | Reject — disproportionate |
| **O4 — side table** | map session → raw source in a separate key | ✅ | extra key, cleanup, lifetime coupling | Reject — over-engineered for a diagnostic field |

### 4.1 Why O2 is additive and safe

- All existing records decode with `sourceWire == nil` (Swift `JSONDecoder` ignores absent optional
  keys), so **no migration** and no behaviour change for old data.
- Encoding becomes `sourceWire ?? rawValue`; for every known value that is byte-identical to today.
- Because `source` is provenance only (§5), the field cannot influence protection.
- It also makes future values **observable** in diagnostics instead of invisible.

### 4.2 If you prefer the minimum change

O1 alone (tolerant decode, no new field) still satisfies requirements 1, 2, 5, 6 and is operable; it
only fails 4's "lossless" goal. **This is your call — it is listed as D-18.**

---

## 5. Proof that an unknown source cannot grant authorization (requirement 6)

**Claim:** no value of `FlintSessionSource` — known, future, or degraded — can grant authorization,
weaken protection, or bypass a confirmation.

**Method:** exhaustive usage audit of the type in FlintCore.

| Fact | Evidence |
| --- | --- |
| `FlintSessionSource` is referenced in only **13 places**, all in three files | `FlintSessionAuthority.swift:35,53,237,429,435`; `FlintSessionController.swift:473,517,570`; `FlintSessionLifecycle.swift:5,68,97,121,152` |
| It is **absent** from `FlintRuleArbiter.swift`, `FlintProtectionPolicy.swift`, `FlintBreakAuthorization.swift` | targeted search — the only `source` identifier in the arbiter is a **local variable for the rule object**, unrelated to this enum |
| There is **no** `switch` over the enum and **no** `allCases` iteration | zero `case .shortcut` matches; all `allCases` hits are `FlintRuleStoreKey` |
| Its uses are: persisted `source` field in authority state, a parameter to `startBlockNow`, and the provenance argument when emitting a history event | the 13 references above |

**Therefore:** authorization decisions read the rule, tier, and confirmation ticket — never the
session provenance. A degraded `source` can change *what history says about how a session started*;
it cannot change *whether a session may start, stop, or weaken anything*.

**Limits of this proof:** it is a structural/source audit, not a runtime test. The runtime half —
`FlintRuleArbiter` refusing non-interactive confirmation — is covered by existing arbiter tests, and
the new NFC-specific assertion belongs in S5 (`X-10`).

---

## 6. Test plan (XCTest — NOT RUN)

These must pass on macOS before any production change:

| ID | Test | Purpose |
| --- | --- | --- |
| T-1 | encode `.nfc` → `"nfc"` | exact wire output |
| T-2 | decode `"nfc"` → `.nfc` | new value works |
| T-3 | decode each legacy value → same case | old data |
| T-4 | decode `"gesture_2027"` → `.unknown`, no throw | future value tolerated |
| T-5…T-8 | `"NFC"`, `""`, `42`, `null` → **throw** | malformed fail-closed |
| T-9 | full `Generation` JSON with `"nfc"` decodes | authority state integrity |
| T-10 | full `Generation` JSON with malformed source → throws | no silent defaulting |
| T-11 | **new → old build** simulation: `"nfc"` under a strict decoder | documents that a shipped strict build would throw (and that none is in the field) |
| T-12 | history round trip with `source:"nfc"` | String path unaffected |
| T-13 | authority encode/decode for all legacy values is byte-identical | no regression |
| T-14 | **O2 only:** `"gesture_2027"` → encode → decode preserves the raw value | lossless |
| T-15 | **O2 only:** records without `sourceWire` decode unchanged | additive safety |
| T-16 | protection-state preservation: session survives a decode cycle with a future source | state not dropped |

**T-1…T-13 are not run. T-14…T-16 apply only if O2 is approved.**

---

## 7. Recommendation

1. **Adopt the tolerant decoder** (known → case; well-formed future → `.unknown`; malformed → throw).
2. **Choose O2** if provenance fidelity is worth two optional fields; otherwise accept O1's loss
   explicitly. Recommend **O2**, because it is additive, migration-free, and removes the only real
   objection to the tolerant design.
3. **Do not ship any of it until T-1…T-16 pass on macOS.**
4. Correct the earlier framing in `13-*` and Phase 0 docs from "protects downgrades" to
   "protects against future additions; no downgrade exposure exists today because nothing shipped."
