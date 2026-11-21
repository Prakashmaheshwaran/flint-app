# D-05 / D-18 — Final O2 serialization design

**Status:** design + executed model tests. **Production authority serialization NOT modified.**
**Decision:** O2 — additive `sourceWire: String?` preservation — **approved conditionally**.

---

## 1. Shape

Existing required field stays exactly as it is; one optional field is added.

| Field | Type | Presence | Meaning |
| --- | --- | --- | --- |
| `source` | `String` | **required, unchanged** | the **typed** wire name this build understands |
| `sourceWire` | `String?` | **new, optional, additive** | the **original** wire value, only when it differs from `source` |

Absent `sourceWire` means "the original value was exactly `source`" — which is true for **every
record written before this change**, so no migration exists.

---

## 2. Decode rules

```
1. classify(source):
     MALFORMED            → REJECT (throw). Corrupt data must not be defaulted.
     KNOWN                → typed = that case
     FUTURE               → typed = .unknown          (a required field must hold a value we know)
2. if sourceWire == nil      → effective = source; omit the field on re-encode
3. classify(sourceWire):
     MALFORMED            → REJECT (throw)
4. if sourceWire == source   → effective = source; omit on re-encode (canonical form)
5. else (they differ):
     legal ONLY when typed == .unknown AND sourceWire is FUTURE
     otherwise            → REJECT (throw). Two different known values, or a known typed value
                            beside an unrelated raw value, is corruption — not a variant.
6. effective = sourceWire    (the true original)
```

## 3. Encode rules

```
source     = typed.wireName
sourceWire = (effective != typed.wireName) ? effective : nil     // omit redundancy
```

## 4. Precedence and consistency (the two rules that matter)

| Question | Answer |
| --- | --- |
| Which field drives **behaviour**? | `source` (the typed one). Nothing else is consulted. |
| Which field carries **provenance**? | `sourceWire` when present, else `source`. |
| What if they disagree? | Only legal for `source == "unknown"` + a well-formed future `sourceWire`. **Any other disagreement throws.** |
| Can they silently diverge? | **No.** A divergent pair that is not the single legal shape is rejected at decode. |

Because `typed` is what any code branches on, a preserved raw value can never make the app behave as
if it understood something it does not.

---

## 5. Invariants (each mapped to an executed test)

| # | Invariant | Test | Result |
| --- | --- | --- | --- |
| I-1 | Known values decode to the correct typed representation | O2-01, O2-03, O2-15 | PASS |
| I-2 | Well-formed future values are preserved exactly | O2-05, O2-06 | PASS |
| I-3 | Decode → encode never replaces an original with `"unknown"` | O2-08, O2-09 | PASS |
| I-4 | Malformed data still fails closed | O2-12, O2-13 | PASS |
| I-5 | Typed and raw never silently disagree | O2-10, O2-11 | PASS |
| I-6 | Precedence/consistency defined | O2-14 (redundancy canonicalised) | PASS |
| I-7 | Existing serialized data remains compatible | O2-15 (all 7 legacy values unchanged) | PASS |
| I-8 | Provenance cannot affect authorization/confirmation/protection | O2-17 + §6 audit | PASS (structural) |
| I-9 | Future value can never become a known typed value | O2-16 | PASS |

**17/17 O2 tests pass in the executed Java suite (170/170 total).**

---

## 6. Why provenance cannot affect authorization (restated with the new field)

The new field is *more* data, so the earlier audit had to be re-checked:

- `FlintSessionSource` is referenced in 13 places, none in `FlintRuleArbiter`,
  `FlintProtectionPolicy`, or `FlintBreakAuthorization`.
- `sourceWire` is proposed as a field on `FlintSessionAuthority.Generation` /
  `PreviousApplication` only — the same structs whose `source` is never consulted for authorization.
- `AuthoritySource` in the reference model exposes exactly three members — typed value, effective
  wire, and a "was it stored" flag (O2-17). There is no grant, permission, or tier member to leak.
- The typed field is what a downgrade-affected build would branch on, and for a future value that is
  **always** `.unknown` (O2-16) — a value that grants nothing.

**What still must be proven at runtime:** the arbiter's non-interactive refusal (`FlintRuleArbiter.swift:172`)
is covered by existing arbiter tests; the NFC-specific assertion lands in S5 as `X-10`.

---

## 7. Compatibility matrix

| Reader \ Writer | current build (no field) | this build, known value | this build, future value |
| --- | --- | --- | --- |
| current build (strict enum) | ✅ | ✅ (same as today) | ❌ throws — **but no such build has shipped** |
| this build | ✅ | ✅ | ✅ (preserved) |
| later build knowing the value | ✅ | ✅ | ✅ (typed, wire omitted) |

**Honest note:** the "current build" row is only theoretical. Flint has never shipped NFC, so no
build in the field lacks the `nfc` case. The decoder's value is forward-looking, not a rescue for
existing installs.

---

## 8. Required tests before production change (Swift, NOT RUN)

T-1…T-16 from `d05-lossless-decoding-analysis.md` §6, plus:

| ID | Test |
| --- | --- |
| T-17 | `Generation` with `source:"unknown"` + `sourceWire:"gesture_2027"` decodes; re-encodes identically |
| T-18 | `Generation` with `source:"manual"` + `sourceWire:"gesture_2027"` **throws** |
| T-19 | `Generation` without `sourceWire` decodes and emits no `sourceWire` |
| T-20 | Provenance round trip survives a full authority save/load cycle |

---

## 9. What is deliberately not done

- No edit to `FlintSessionAuthority.swift`, `FlintSessionLifecycle.swift`, or any production file.
- No schema migration (none needed).
- No decision about *rendering* a preserved value in the UI (that is display work, S5).
