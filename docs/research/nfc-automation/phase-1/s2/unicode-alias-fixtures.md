# D-19 — Unicode alias fixtures (Unicode scalar values)

**Approved rule:** the alias limit is **1–64 Unicode scalar values**.
**Not** Kotlin UTF-16 length. **Not** Swift grapheme-cluster count.
**Status:** Java executed; Kotlin and Swift **NOT RUN**.

---

## 1. Definitions (the disagreement this resolves)

| Unit | ASCII `a`×64 | `a`×63 + 🌙 | `e` + U+0301 | U+1D11E |
| --- | --- | --- | --- | --- |
| UTF-16 code units (Java/Kotlin `length`) | 64 | **65** | 2 | 2 |
| Unicode scalar values (the rule) | 64 | **64** | **2** | **1** |
| Grapheme clusters (Swift `String.count`) | 64 | 64 | **1** | 1 |
| Code points (Java `codePointCount`) | 64 | 64 | 2 | 1 |

The `a`×63 + 🌙 row is the decisive case: UTF-16 length says 65 (would **wrongly reject**), scalars
say 64 (correctly accept). Test `U-14` proves the implementation accepts it; `U-15` proves the same
string really is 65 UTF-16 units.

> Note: code points and scalar values differ only for lone surrogates. A *well-formed* string has
> identical counts, so the practical difference is that scalar counting **rejects malformed text**
> instead of measuring it.

---

## 2. Fixture table (normative)

`A` = accepted, `R:<error>` = rejected.

| ID | Alias (escaped) | Scalars | UTF-16 | Graphemes | Expected | Java result |
| --- | --- | --- | --- | --- | --- | --- |
| U-08 | `Bedroom` | 7 | 7 | 7 | A | ✅ A |
| U-09 | `\uD83C\uDF19 Bedroom` (🌙 Bedroom) | 9 | 10 | 9 | A | ✅ A |
| U-10 | `\uD834\uDD1E Study` (𝄞 Study) | 8 | 9 | 8 | A | ✅ A |
| U-11 | `e\u0301tude` (étude, decomposed) | 6 | 7 | 5 | A | ✅ A |
| U-12 | `a`×64 | 64 | 64 | 64 | A | ✅ A |
| U-13 | `a`×65 | 65 | 65 | 65 | R: `ALIAS_TOO_LONG` | ✅ R |
| U-14 | `a`×63 + 🌙 | **64** | **65** | 64 | **A** | ✅ A |
| U-16 | `a`×64 + 🌙 | 65 | 66 | 65 | R: `ALIAS_TOO_LONG` | ✅ R |
| U-17 | `bed\nroom` | 8 | 8 | 8 | R: `ALIAS_CONTROL_CHARS` | ✅ R |
| U-18 | `bed\u0000room` | 8 | 8 | 8 | R: `ALIAS_CONTROL_CHARS` | ✅ R |
| U-19 | `bed\u007Froom` (DEL) | 8 | 8 | 8 | R: `ALIAS_CONTROL_CHARS` | ✅ R |
| U-20 | `\t \n` | 3 | 3 | 3 | R: `ALIAS_EMPTY` (trimmed) | ✅ R |
| U-21 | `bed\uD800room` (lone high surrogate) | — | 8 | — | R: `SCALAR_INVALID` | ✅ R |
| U-22 | `\u0301` (combining acute alone) | 1 | 1 | 1 | A | ✅ A |
| U-05 | `\uD800` | — | 1 | — | R: `SCALAR_INVALID` | ✅ R |
| U-06 | `\uDC00` (lone low surrogate) | — | 1 | — | R: `SCALAR_INVALID` | ✅ R |

**Validation order** (normative): empty-after-trim → `ALIAS_EMPTY`; invalid Unicode →
`SCALAR_INVALID`; >64 scalars → `ALIAS_TOO_LONG`; control characters → `ALIAS_CONTROL_CHARS`.

Trimming happens first, which is why `\t \n` reports `ALIAS_EMPTY` rather than
`ALIAS_CONTROL_CHARS`. That ordering is part of the contract, not an accident.

---

## 3. Implementation notes per language (this is where implementations drift)

### Java — as executed
`scalarCount(String)` walks `char`s: a high surrogate must be followed by a low surrogate (counts 1),
a lone low surrogate is invalid. `String.length()` is **never** used for the limit.

### Kotlin — NOT RUN, guidance
`String.length` is UTF-16 units and `String.codePointCount` counts lone surrogates as code points.
**Neither is sufficient.** Port `scalarCount` verbatim: reject an unpaired high/low surrogate.

### Swift — NOT RUN, guidance
Use `alias.unicodeScalars.count` (scalars, not `alias.count`, which is graphemes).
**Caveat:** a Swift `String` cannot hold an unpaired surrogate, so `SCALAR_INVALID` is unreachable
from a native Swift string. It can still arrive from decoded JSON (`"\uD800"` escape) — Foundation may
reject or substitute it, so the Swift validator must still handle the *absence* of a valid scalar
sequence gracefully rather than assume a well-formed string.

---

## 4. Cross-platform agreement status

| Pair | Agree? |
| --- | --- |
| Java ↔ the specification | ✅ 22/22 Unicode tests pass |
| Java ↔ Kotlin | ❌ **NOT RUN** — no Kotlin toolchain |
| Java ↔ Swift | ❌ **NOT RUN** — no Swift toolchain |

**Requirement "Java, Kotlin and Swift must agree" is not yet satisfied.** The table above is the
fixture set both implementations must be run against; until they are, only Java is demonstrated.

---

## 5. Why scalar values (rationale, for the record)

Scalar values are the only unit that is (a) well-defined across languages, (b) independent of
encoding, and (c) rejects malformed text rather than silently measuring it. UTF-16 units make the
limit platform-dependent (BMP-heavy aliases get twice the room of emoji-heavy ones); grapheme
clusters make it depend on the Unicode segmentation tables version, which differs between OS
releases. Neither is stable enough to be a stored-contract rule.
