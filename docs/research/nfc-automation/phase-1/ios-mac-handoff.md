# iOS Mac handoff — exact state, commands, expected results

**Nothing in this document has been executed.** The authoring host is Windows: no macOS, Xcode,
Swift, SwiftPM, XcodeGen or `make`. This is a handoff, not a result.

Source state captured at freeze: branch `feat/nfc-phase1-s2`, base `491afca`, **0 commits ahead**.
The whole feature is uncommitted/untracked on top of that base.

---

## 1. Exact source state

### New files (7)

| File | Lines | SHA-256 (first 12) |
|---|---|---|
| `ios-app/Flint/Features/NFC/NfcScanModel.swift` | 144 | `51C3A693E0BF` |
| `ios-app/Flint/Features/NFC/NfcScanView.swift` | 145 | `DC9F3881C1F4` |
| `ios-app/Flint/Features/NFC/NfcTagsView.swift` | 313 | `3AF19DF3C4F3` |
| `ios-app/Packages/FlintCore/Sources/FlintCore/FlintNfcPayload.swift` | 110 | `CA57E843EE44` |
| `ios-app/Packages/FlintCore/Sources/FlintCore/FlintNfcRegistration.swift` | 298 | `5CCA559FC544` |
| `ios-app/Packages/FlintCore/Sources/FlintCore/FlintNfcSessionStarter.swift` | 58 | `0BAA9A4D5897` |
| `ios-app/Tests/FlintNfcPayloadTests.swift` | 123 | `1270E7BE6D5E` |

### Modified files (2 — these are the only existing files touched)

| File | Change |
|---|---|
| `ios-app/project.yml` | one line: `INFOPLIST_KEY_NFCReaderUsageDescription` under the host target's `settings.base` |
| `ios-app/Flint/Features/Settings/SettingsView.swift` | one `NavigationLink` row: "NFC tags" |

No other iOS file was changed. Confirm with:

```sh
git status --porcelain -uall | grep ios-app
# expect exactly: 2 x " M" and 7 x "??"
```

### Contract fixture package (unchanged by this work, but part of the proof)

`nfc-contract/swift-conformance/` — `Package.swift` (19), `Sources/FlintNfcContract/Contract.swift` (293),
`Tests/FlintNfcContractTests/FlintNfcContractTests.swift` (251, **27 test methods**).

---

## 2. Command sequence

### Step 1 — prove the shared contract before touching the app

```sh
cd nfc-contract/swift-conformance
swift --version            # expect 5.9 or newer
swift test 2>&1 | tee swift-baseline.txt
```

**Expected: 27 tests, 0 failures.** The full list is in the test file; it covers:

- `test01` fixtures match the shared reference byte-for-byte
- `test02` payload layout · `test03` decode round trip
- `test04` version rejected · `test05` CRC known answer `0xF4` · `test06` CRC empty = init
- `test07` table == bitwise · `test08` single-bit corruption · `test09` truncation
- `test10` all-zero token · `test11` flags ignored
- `test12`–`test16` Unicode scalar counting and alias limits
- `test17`–`test19` debounce boundaries, no slide, backwards clock
- `test20`–`test25` registry round trip, future source preserved, legacy records unchanged
- `test26`–`test27` resolver: execute/unknown/malformed/deleted/debounce

**If any of these fail, stop.** The app's codec is a port of this one; a failure here invalidates
everything downstream.

### Step 2 — generate, build, test the app

```sh
make ios-gen        # XcodeGen: ios-app/project.yml -> ios-app/Flint.xcodeproj
make ios-build      # app + 4 extensions, simulator, no signing
make ios-test       # unit tests on the first available iPhone simulator
```

Direct equivalent:

```sh
xcodebuild -project ios-app/Flint.xcodeproj -scheme Flint \
  -destination 'platform=iOS Simulator,name=iPhone 17' build
xcodebuild -project ios-app/Flint.xcodeproj -scheme Flint \
  -destination 'platform=iOS Simulator,name=iPhone 17' test
```

**Expected new tests: `FlintNfcPayloadTests`, 7 methods** — shared vectors, CRC KAT, rejection
matrix, token-shape helpers, disabled tag never triggers, malformed refuses before lookup, debounce.

**Likely first-build issues** (the code has never met a compiler):

| Symptom | Fix |
|---|---|
| `NFCNDEFReaderSessionDelegate` conformance error | The SDK may require `readerSession(_:didDetect:)` in addition to the deprecated `didDetectNDEFs`. Add it and forward to `handle(message:)`. |
| `@testable import FlintCore` unresolved | Confirm the unit-test target links the `FlintCore` package product. |
| Strict-concurrency isolation warnings treated as errors | The model updates state on the main queue only; add `@MainActor` annotations if the project enables Swift 6 mode. |

### Step 3 — entitlement and provisioning (Account Holder)

The capability is **absent and unrequested**. Do not add it to source before it is granted.

Exact checks, in order:

1. **Portal → Certificates, Identifiers & Profiles → Identifiers → `com.flint.peakfocus`.**
   Confirm *Near Field Communication Tag Reading* is listed and enabled.
2. **Xcode → target `Flint` → Signing & Capabilities → + Capability → Near Field Communication Tag
   Reading.** This writes the entitlement:
   ```xml
   <key>com.apple.developer.nfc.readersession.formats</key>
   <array>
       <string>NDEF</string>
   </array>
   ```
   Record the **exact array** Apple writes. `NDEF` alone is sufficient here: the **token** is
   authoritative. `TAG` additionally exposes the UID, which Flint treats as a non-secret hint and
   never as identity.
3. If the capability is **not** selectable: submit an entitlement request for App ID
   `com.flint.peakfocus`, record the reference and date. Do not hand-edit
   `ios-app/Flint/Flint.entitlements` in the meantime.
4. **Provisioning profile:** after the App ID changes, regenerate the profile and confirm the local
   profile in `~/Library/MobileDevice/Provisioning Profiles/` contains
   `com.apple.developer.nfc.readersession.formats`. A build signed with a stale profile fails at
   install with a missing-entitlement error.
5. Confirm `CODE_SIGN_ENTITLEMENTS = Flint/Flint.entitlements` still resolves (it is set in
   `project.yml:59`), and that `Config/Signing.local.xcconfig` (untracked, owner-local) supplies the
   team.

### Step 4 — usage description check (no device needed)

```sh
plutil -p "$(find ~/Library/Developer/Xcode/DerivedData -name 'Flint.app' -maxdepth 6 | head -1)/Info.plist" \
  | grep NFCReaderUsageDescription
```

Expected:

```
"NFCReaderUsageDescription" => "NFC reading lets Flint start a focus session when you tap one of your own focus tags."
```

With `GENERATE_INFOPLIST_FILE: YES`, the key comes from
`project.yml` → `INFOPLIST_KEY_NFCReaderUsageDescription`. **An app that opens a reader session
without this string is terminated by the OS.**

### Step 5 — device

Core NFC does not run in the Simulator. Follow `ios-device-checklist.md`.

---

## 3. F-00 — the Swift correction awaiting your compiler

The acceptance gate found a **BLOCKER**: `FlintNfcRegistry.reassign` and `setEnabled` mutated a
`let current` array (Swift arrays are value types), which could not compile.

It is **fixed in source** (`var current` at both sites). It is **not verified** — there is no Swift
compiler on the authoring host. Treat the first `xcodebuild` as the verification of F-00
specifically, and of seven earlier compile-level corrections generally.

If `FlintNfcRegistration.swift` still fails around lines 141–160, send the exact diagnostic; the
surrounding code is small and self-contained.

## 4. Send back

1. `swift-baseline.txt` — pass/fail count (expect 27/0).
2. The `xcodebuild test` result bundle path, and the NFC test results (expect 7/0).
3. The exact `com.apple.developer.nfc.readersession.formats` value granted, and the profile date.
4. Any compile diagnostics, verbatim.
5. The completed `ios-device-checklist.md`.

Do not report iOS as verified until 1–3 are green and the device checklist has real outcomes.
