# D-05 — `FlintSessionSource` serialization compatibility: proposal and evidence

**Status: PROPOSAL ONLY — production code NOT changed.** Per your instruction, this is presented for
review before any edit to `ios-app`.

---

## 1. The question

Adding `case nfc` to `FlintSessionSource` — is it safe for already-persisted data, and what exactly
must happen when a build meets a `source` value it does not know?

---

## 2. Evidence (verified in source)

| # | Fact | Where |
| --- | --- | --- |
| E-1 | The enum's raw values are declared as the focus-history wire names and must stay stable | `FlintSessionLifecycle.swift:3-5` |
| E-2 | Focus history stores `source` as **`String?`**, not the enum | `FlintHistoryEvent.swift:59` |
| E-3 | Android stores `source` as **`String?`** | `HistoryEvent.kt:34` |
| E-4 | The **only** strict decode of the enum is durable session-authority state | `FlintSessionAuthority.swift:35` (`Generation.source`), `:53` (`PreviousApplication.source`) |
| E-5 | There is **no** exhaustive `switch` over the enum anywhere (0 matches for `case .shortcut` / `case .focusFilter`) and **no** `allCases` iteration or `.source ==` comparison | repo-wide search |
| E-6 | `source` is re-emitted into history on recovery | `FlintSessionPersistence.swift:238` |
| E-7 | No authorization or protection decision reads `source`; it is carried as provenance only | all usages are construction, persistence, and emission |
| E-8 | The codebase pervasively uses `(try? JSONDecoder().decode(...)) ?? default` | e.g. `FlintGroupStore.swift:43,56,112,154,168,179` |

**Consequence of E-4 + E-8:** a decode failure in authority state does not surface loudly; it degrades
to a default. For durable *protection* state that is the dangerous direction — a newer build's
`"nfc"` value could make an older build lose session state rather than reject the whole record.
A tolerant decode is therefore **protection-preserving**, not permissive.

---

## 3. Is `.unknown` a "permissive default"?

No — and this was checked rather than assumed:

- `source` participates in **no** authorization, tier, or arbitration decision (E-7).
- Its only effects are (a) the provenance recorded in history and (b) the `source` argument when a
  recovered session re-emits its `started` event (E-6).
- Degrading to `.unknown` therefore loses **fidelity**, never **authority**.

This is the distinction the requirement demands: **a value that grants nothing** may be defaulted
conservatively; **a value that grants something** may not.

---

## 4. Proposed behaviour (normative)

| Input | Class | Behaviour |
| --- | --- | --- |
| `"manual"`, `"preset"`, `"shortcut"`, `"pomodoro"`, `"focus_filter"`, `"legacy"`, `"unknown"` | KNOWN | decode to the matching case — **unchanged** |
| `"nfc"` | KNOWN (new) | decode to `.nfc` |
| any other **well-formed** identifier (`^[a-z][a-z0-9_]{0,31}$`), e.g. `"gesture_2027"` | FUTURE | decode to **`.unknown`**; documented degradation, no authority gained |
| not a string, `""`, uppercase, leading digit, spaces, >32 chars | MALFORMED | **throw `DecodingError.dataCorrupted`** — identical to today's behaviour, so corruption still fails closed and reaches the existing recovery path |

### 4.1 Proposed Swift implementation (NOT applied)

```swift
// FlintSessionLifecycle.swift — additive only; existing cases and raw values untouched.
public enum FlintSessionSource: String, Codable, Equatable, Sendable, CaseIterable {
    case manual, preset, shortcut, pomodoro
    case focusFilter = "focus_filter"
    case legacy, unknown
    case nfc                                    // ADDED

    /// Tolerates well-formed values from newer builds; rejects malformed data.
    /// `.unknown` grants nothing: `source` is provenance only (no authorization reads it).
    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        if let known = FlintSessionSource(rawValue: raw) {
            self = known
            return
        }
        guard FlintSessionSource.isWellFormedWireIdentifier(raw) else {
            throw DecodingError.dataCorruptedError(
                in: try decoder.singleValueContainer(),
                debugDescription: "malformed session source: \(raw.debugDescription)")
        }
        self = .unknown                            // FUTURE value: explicit, documented, non-permissive
    }

    private static func isWellFormedWireIdentifier(_ s: String) -> Bool {
        guard let first = s.first, first.isLowercase, first.isASCII,
              (1...32).contains(s.count) else { return false }
        return s.allSatisfy { $0.isLowercase && $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_") }
    }
}
```

Encoding is left as the synthesised raw-value encoder, so a value written by this build is exactly the
lowercase wire name. **No change** to `encode(to:)`, to any existing case, or to any raw value.

### 4.2 What is deliberately *not* proposed

- No new case with associated values (would remove the `String` raw type and ripple everywhere).
- No `sourceWire: String?` field on `Generation` — it would be a schema addition for diagnostics only.
  If you want future values observable, that is a separate, additive change (**D-18**, deferred).
- No change to `FlintRuleArbiter`, `FlintProtectionPolicy`, or any enforcement type.

---

## 5. Test matrix

| ID | Case | Expected | Where it runs |
| --- | --- | --- | --- |
| T-1 | encode `.nfc` → `"nfc"` | exact string | XCTest (macOS) |
| T-2 | decode `"nfc"` | `.nfc` | XCTest |
| T-3 | decode each of the 7 legacy values | original case | XCTest |
| T-4 | decode `"gesture_2027"` | `.unknown`, no throw | XCTest |
| T-5 | decode `"NFC"` | throws | XCTest |
| T-6 | decode `""` | throws | XCTest |
| T-7 | decode `42` (JSON number) | throws | XCTest |
| T-8 | decode `null` | throws | XCTest |
| T-9 | full `Generation` JSON containing `"nfc"` | decodes; `source == .nfc` | XCTest |
| T-10 | full `Generation` JSON containing malformed source | throws (state not silently defaulted) | XCTest |
| T-11 | downgrade simulation: `Generation` written with `"nfc"`, read by tolerant decoder | decodes to `.unknown` | XCTest |
| T-12 | history round trip with `source: "nfc"` | preserved verbatim (String path unaffected) | XCTest |
| T-13 | no regression: authority encode/decode with every legacy value | byte-identical fields | XCTest |

### 5.1 Model-level results (executed)

The classification logic is **executable today** in the reference suite, which encodes the same rules:

| ID | Assertion | Result |
| --- | --- | --- |
| D-01 | `"manual"` → KNOWN | PASS |
| D-02 | `"focus_filter"` → KNOWN | PASS |
| D-03 | `"nfc"` → KNOWN | PASS |
| D-04 | `"unknown"` → KNOWN | PASS |
| D-05 | `"gesture_2027"` → FUTURE | PASS |
| D-06 | `"NFC"` → MALFORMED | PASS |
| D-07 | `""` → MALFORMED | PASS |
| D-08 | `"9nfc"` → MALFORMED | PASS |
| D-09 | `"nfc tag"` → MALFORMED | PASS |
| D-10 | `42` → MALFORMED | PASS |
| D-11 | `null` → MALFORMED | PASS |
| D-12 | 33-char identifier → MALFORMED | PASS |
| D-13 | classifier never throws on hostile input | PASS |

**These are model results, not Swift results.** The Swift tests T-1…T-13 are **NOT RUN** — there is no
Swift toolchain on this host. They must be run on macOS before the change is merged.

### 5.2 Why the model results are still useful

They prove the *decision table* is complete and internally consistent, and they give the Swift
implementer a normative table to code against. They do **not** prove Swift's `DecodingError`
propagation, `Data`/`String` semantics, or the authority round trip.

---

## 6. Risks of this proposal

| Risk | Assessment |
| --- | --- |
| Tolerant decode masks a future *malformed* value that should have failed | Mitigated: the identifier grammar gate is deliberately strict (lowercase ASCII, ≤32, leading letter) |
| A future value silently becomes `.unknown`, losing provenance | Accepted for v1; D-18 offers an additive fix |
| Adding `init(from:)` changes decoding for **all** consumers of the enum | Only authority structs decode it (E-4); history is `String` |
| Custom decoder diverges from synthesised encoder | Encoder untouched; T-1 asserts exact wire output |

---

## 7. What must be true before this is applied

1. You approve this table (`decision-register.md` **D-05**).
2. Swift tests T-1…T-13 run and pass on macOS.
3. `verify-ios` is green with no change to arbiter/policy tests.
4. The change lands in the **same commit series** as the payload work, before any NFC start path exists.

## 8. Recommendation

**Adopt**, with the malformed-throws behaviour retained exactly as today. It is the smallest change
that (a) lets newer builds write `nfc`, (b) keeps older builds from losing protection state, and
(c) refuses to silently accept corrupt data.
