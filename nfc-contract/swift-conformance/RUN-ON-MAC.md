# Run the Swift conformance suite on macOS

**Status: NOT EXECUTED.** The authoring host is Windows with no Swift toolchain. Everything below is
the exact procedure; **do not report these tests as passed until `swift test` actually runs.**

---

## 1. Prerequisites

| Requirement | Minimum |
| --- | --- |
| macOS | 13 Ventura or newer (package declares `.macOS(.v13)`) |
| Xcode | 15.x or newer **or** a standalone Swift 5.9+ toolchain |
| Network | **not required** — the package has zero dependencies |
| Flint repo | **not required** — this package is standalone |
| Apple Developer account | **not required** — no entitlements, no signing |

Verify:

```sh
swift --version    # expect "Swift version 5.9" or newer
xcodebuild -version  # optional
```

---

## 2. Get the directory onto the Mac

The harness lives in the NFC worktree:

```
flint-nfc-phase1/nfc-contract/swift-conformance/
├── Package.swift
├── Sources/FlintNfcContract/Contract.swift
└── Tests/FlintNfcContractTests/FlintNfcContractTests.swift
```

Copy that whole `swift-conformance` folder anywhere on the Mac (AirDrop, `scp`, git worktree clone).
It does **not** need to live inside `flint-app`.

> **Do not** add these files to `ios-app` or to `Flint.xcodeproj`. They are a test-only artifact.

---

## 3. Run

```sh
cd /path/to/swift-conformance
swift test 2>&1 | tee swift-test-output.txt
```

Expected final lines:

```
Test Suite 'All tests' passed at ...
     Executed 27 tests, with 0 failures (0 unexpected) in ...
```

---

## 4. What to check beyond "it passed"

1. **Fixture parity.** `swift test` includes `test01_FixturesMatchReference`, which asserts the four
   shared vectors. They must equal `nfc-contract/payload-vectors.txt` exactly:

   ```
   000102030405060708090a0b0c0d0e0f  ea  01000102030405060708090a0b0c0d0e0f00ea
   101112131415161718191a1b1c1d1e1f  bf  01101112131415161718191a1b1c1d1e1f00bf
   ffffffffffffffffffffffffffffffff  c2  01ffffffffffffffffffffffffffffffff00c2
   00112233445566778899aabbccddeeff  ce  0100112233445566778899aabbccddeeff00ce
   ```
2. **CRC check value.** `test05_CRCKnownAnswer` must produce `0xF4` for `123456789`.
3. **Unicode.** `test13` must confirm a 64-scalar alias that is 65 UTF-16 units is **accepted**.

If any of those three fail, **stop** — it means Swift disagrees with Java/Kotlin on a load-bearing
rule, and the contract must be re-examined before any iOS work.

---

## 5. Reporting

Paste back:

- the `swift --version` line,
- the last 5 lines of `swift-test-output.txt`,
- confirmation of the three checks in §4.

Then D-16/D-19's "identical in Java, Kotlin and Swift" condition moves from **2 of 3** to **3 of 3**.

---

## 6. Cleanup

```sh
rm -rf /path/to/swift-conformance/.build
```

No system state, no Flint files, and no signing material are touched by this procedure.

---

## 7. If `swift test` fails to compile

Report the exact compiler errors. The most likely causes, in order:

| Symptom | Likely cause |
| --- | --- |
| `no such module 'FlintNfcContract'` | `Sources/FlintNfcContract/Contract.swift` not copied, or package layout changed |
| `ambiguous use of 'count'` / Data index errors | Swift version older than 5.9 |
| `value of type 'Data' has no member 'prefix'` | use `Data(good.prefix(len))`; report it rather than editing the contract |

**Do not "fix" a failing assertion by weakening it.** A failure here is a real finding.
