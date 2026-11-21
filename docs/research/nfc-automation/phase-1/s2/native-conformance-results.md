# Native conformance results — Kotlin and Swift

**Status:** Kotlin **EXECUTED (87/87)** · Swift **NOT RUN** (no toolchain).
No production integration, no Android/iOS framework, no new dependencies for Flint.

---

## 1. Toolchains actually available

| Toolchain | Available? | Detail |
| --- | --- | --- |
| Java 17 (`javac`/`java`) | ✅ | OpenJDK 17.0.17 — reference suite, **194/194** (incl. AMB-01…14, IDGEN-01…10) |
| **Kotlin** | ✅ **found** | `kotlinc-jvm 2.2.10` compiled directly from the Gradle cache (`kotlin-compiler-embeddable-2.2.10.jar` + stdlib + coroutines + annotations). **No Gradle, no downloads.** |
| Swift / Xcode | ❌ | Windows host; no `swift`, no `swiftc`, no macOS |
| Android SDK | ✅ (not used) | NFC APIs irrelevant to a JVM-only contract test |

The Kotlin toolchain was discovered inside the existing Gradle cache. Nothing was installed and no
dependency was added to Flint.

---

## 2. Kotlin results — EXECUTED

| Item | Value |
| --- | --- |
| Command | `java -cp "<compiler>;<stdlib>;<coroutines>;<annotations>" org.jetbrains.kotlin.cli.jvm.K2JVMCompiler -no-stdlib -no-reflect -classpath "<stdlib>" src\Contract.kt src\ContractTests.kt -d out` |
| Compiler | `kotlinc-jvm 2.2.10 (JRE 17.0.17+10-LTS)` |
| Run | `java -cp "out;<stdlib>" flint.nfc.ContractTests` |
| **Result** | **87 passed, 0 failed (of 87)** · exit 0 (incl. D-20 / D-21 cases) |
| Output | `nfc-contract/kotlin-conformance/kotlin-test-output.txt` |

### 2.1 Coverage

| Area | IDs | Result |
| --- | --- | --- |
| **Shared fixtures (byte-identical to Java)** | FIX-01…FIX-04 | ✅ 4/4 |
| CRC known answer (`123456789` → `0xF4`) | KAT-01, KAT-02, KAT-03, KAT-06 | ✅ |
| Payload encode/decode/reject | P-01…P-17 | ✅ |
| Single-bit corruption (152 bits) | BIT-01 | ✅ 0 accepted |
| Truncation 0–30 except 19 | TRUNC-01 | ✅ 30/30 rejected |
| Identifier validation | I-01…I-06 | ✅ |
| **Unicode scalar counting** | U-01…U-22 | ✅ incl. the 64-scalar/65-UTF-16 case |
| Registry + round trip | R-01…R-23 | ✅ |
| Resolver decisions + ordering | X-01…X-11 | ✅ |
| Debounce boundaries 1999/2000/2001 | DEBB-01…DEBB-07 | ✅ |
| **D-05 wire preservation** | L-02…L-07, D-03, D-05 | ✅ |
| **D-20 ambiguity guard** | AMB-01…05, 08, 10, 12, 13 | ✅ |
| **D-21 id allocation** | IDGEN-01, 02, 05, 06, 08 | ✅ |
| Forward compatibility | F-01 | ✅ |

### 2.2 The result that matters most

`FIX-01…FIX-04` prove **Kotlin produces byte-identical payloads to the Java reference** for all four
shared vectors. Java and Kotlin also agree on every shared ambiguity and allocation case.

---

## 3. Swift results — NOT RUN

| Item | Value |
| --- | --- |
| Toolchain | **absent** (Windows; no Swift, no macOS) |
| Harness | SwiftPM package: `nfc-contract/swift-conformance/` |
| Test methods | **27** (`Tests/FlintNfcContractTests/FlintNfcContractTests.swift`) |
| Support code | `Sources/FlintNfcContract/Contract.swift` (payload, CRC bitwise + table, scalars, registry codec, resolver, debounce, O2 dual-field) |
| Instructions | `nfc-contract/swift-conformance/RUN-ON-MAC.md` |
| Status | **NOT RUN — never compiled, never executed** |
| D-20 / D-21 Swift cases | **not yet added** — scheduled for S5 |

The earlier single-file draft imported a module that did not exist and could not have compiled; it is
now a pointer stub. The package is the authoritative harness and is self-contained (zero
dependencies, no Flint integration, no entitlements).

Coverage of the 27 methods: fixtures (1), payload layout/decode/version (3), CRC KAT/empty/table (3),
single-bit corruption (1), truncation (1), all-zero token (1), flag tolerance (1), scalar counting
(2), 64-vs-65 decision (2), control chars (1), combining/supplementary (1), debounce (3), O2
dual-field (5), registry round trip (1), resolver (2).

**It has never been compiled.** Treat it as a specification, not evidence.

---

## 4. Cross-language agreement status

| Pair | Payload/CRC | Scalar counting | Resolver/debounce | O2 dual-field | D-20 / D-21 |
| --- | --- | --- | --- | --- | --- |
| Java ↔ Kotlin | ✅ **proven** | ✅ proven | ✅ proven | ✅ Java only | ✅ **proven** |
| Java ↔ Swift | ❌ not run | ❌ not run | ❌ not run | ❌ not run | ❌ not run |
| Kotlin ↔ Swift | ❌ not run | ❌ not run | ❌ not run | ❌ not run | ❌ not run |

**"Java, Kotlin and Swift agree" is 2 of 3. Three-language parity is NOT claimed.**

---

## 5. What these tests do and do not prove

**They do prove:**
- the contract is implementable in two languages with identical output;
- Kotlin's `String.length`/`codePointCount` pitfalls were avoided (the 64-scalar/65-UTF-16 case passes);
- Kotlin reproduces the CRC and the resolver ordering exactly;
- **duplicate group ids can never cause an execution** (AMB-05, AMB-12) and **allocation never
  reuses an existing id** (IDGEN-04, IDGEN-08).

**They do not prove:**
- Swift behaviour of any kind;
- anything about Android `NfcAdapter`, `Ndef`, Core NFC, or a real tag;
- concurrency behaviour under a real reader callback;
- that a session actually starts in either app (no integration exists).

**No physical or platform-runtime claim is made.**

---

## 6. Reproduce

```bat
:: Kotlin (no Gradle, no downloads)
java -cp "<kotlin-compiler-embeddable-2.2.10.jar>;<kotlin-stdlib-2.2.10.jar>;<kotlinx-coroutines-core-jvm-1.10.2.jar>;<annotations-13.0.jar>" ^
  org.jetbrains.kotlin.cli.jvm.K2JVMCompiler -no-stdlib -no-reflect ^
  -classpath "<kotlin-stdlib-2.2.10.jar>" src\Contract.kt src\ContractTests.kt -d out
java -cp "out;<kotlin-stdlib-2.2.10.jar>" flint.nfc.ContractTests
```

```sh
# Swift (on macOS only — NOT run here)
cd swift-conformance && swift test
```

---

## 7. Artifacts

| Path | Role |
| --- | --- |
| `nfc-contract/java/` | reference implementation + **194**-test suite (executed) |
| `nfc-contract/kotlin-conformance/src/` | Kotlin port + **87**-test suite (**executed**) |
| `nfc-contract/kotlin-conformance/kotlin-test-output.txt` | captured output |
| `nfc-contract/swift-conformance/` | SwiftPM package, 27 XCTest methods (**not run**) |
| `nfc-contract/payload-vectors.txt` | the four shared vectors |
