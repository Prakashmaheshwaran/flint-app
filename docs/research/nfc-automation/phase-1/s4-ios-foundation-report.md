# S4 — iOS native NFC foundation: BLOCKED before implementation

**Status: BLOCKED — no Apple toolchain on the execution host. No iOS source was modified.**
**This is not a completion report.** It records the preflight, the static findings, the exact
blocker, and the handoff a Mac owner needs to finish S4.

---

## 1. Why this phase stopped

| Prerequisite | Required by | Result |
| --- | --- | --- |
| macOS | §7 ("run the existing Swift tests on macOS") | ❌ host is **Windows NT 10.0.26200** |
| `swift` / `swiftc` | compile + XCTest | ❌ **not found** |
| `xcodebuild` / `xcrun` | build the app, run XCTest | ❌ **not found** |
| `xcodegen` | `make ios-gen` (project.yml is the source of truth) | ❌ **not found** |

§7 is explicit: *"If macOS/Xcode is unavailable, stop before claiming completion."* S4's completion
criteria require **executed** Swift tests, so the phase cannot be completed here.

**Baseline Swift test result: NOT RUN** (the 27-method package under
`nfc-contract/swift-conformance/` has never been compiled on any machine in this session).

### Why no production Swift was written

`ios-app/project.yml` globs `sources: - Flint` recursively, so any file added under
`ios-app/Flint/Features/NFC/` is compiled by the *owner's* next `make ios-gen`/build. Writing Swift I
cannot compile would put an unverified file into the production target and could break their iOS
build — worse than adding nothing. Adding it "for later" would also make the repository claim a
foundation that has never been built, which this project's evidence rules forbid.

**Nothing was added, modified, or deleted in `ios-app/`.**

---

## 2. Preflight evidence

| Check | Value |
| --- | --- |
| Worktree | `C:\Users\diino\Desktop\Contributions\flint-nfc-phase1` |
| Branch / HEAD | `feat/nfc-phase1-s2` / `491afca3d4121f48eda0c94f1992b89264a8daa0` |
| Worktree porcelain | 16 entries — the expected NFC work (S1…remediation), no surprises |
| Original checkout | `feat/streaks-experience` @ `491afca`, **49 porcelain / 9 staged / 16 unstaged** — unchanged |
| Unexpected changes | **none** |

Matched the expected state, so no "stop and report worktree ambiguity" condition applied.

---

## 3. Static iOS findings (repository configuration, **not** Apple approval)

| Item | Finding | Evidence |
| --- | --- | --- |
| Deployment target | **iOS 16.0** — Core NFC (`NFCNDEFReaderSession` iOS 11+, tag sessions iOS 13+) is available | `ios-app/project.yml:18-19` |
| `com.apple.developer.nfc.readersession.formats` | **ABSENT** | `ios-app/Flint/Flint.entitlements` contains only `family-controls` + app-groups |
| `NFCReaderUsageDescription` | **ABSENT** | repo-wide search of `ios-app` for `NFCReaderUsageDescription` → 0 matches |
| Any Core NFC usage | **NONE** | search for `CoreNFC` / `readersession.formats` → 0 matches |
| Info.plist generation | `GENERATE_INFOPLIST_FILE: "YES"` with an `info.properties` block | `project.yml:60`, host target `info:` section |
| Entitlements wiring | `CODE_SIGN_ENTITLEMENTS: Flint/Flint.entitlements` | `project.yml:59` |
| Signing identity | **not in the repository** — `Config/Signing.xcconfig` is a stub that `#include?`s an untracked local override | `ios-app/Config/Signing.xcconfig` |
| App ID | `com.flint.peakfocus` | `project.yml:55` |

**Entitlement status: NOT APPROVED, NOT REQUESTED.** Nothing in the repository or in this session
demonstrates that Apple has granted NFC Tag Reading for this App ID. No request was submitted.

---

## 4. What S4 will require when a Mac is available

### 4.1 Files to add (plan only — nothing created)

| File | Purpose |
| --- | --- |
| `ios-app/Packages/FlintCore/Sources/FlintCore/FlintNfcPayload.swift` | 19-byte codec + CRC-8/ATM + `FlintNfcScanResult` (pure, no CoreNFC import) |
| `ios-app/Packages/FlintCore/Sources/FlintCore/FlintNfcAvailability.swift` | `available / unsupported / temporarilyUnavailable` vocabulary |
| `ios-app/Flint/Features/NFC/NfcScanModel.swift` | session lifecycle, one-shot completion guard, state mapping |
| `ios-app/Flint/Features/NFC/NfcScanView.swift` | SwiftUI screen (Ember & Mist tokens, `FlintScreenHeader`) |
| `ios-app/Flint/Features/Settings/...` | one optional row, mirroring `onAccount`/`onNfc` conventions used on Android |
| `ios-app/Tests/FlintNfcPayloadTests.swift` | the shared vectors + CRC KAT + rejection matrix |
| `ios-app/project.yml` | `INFOPLIST_KEY_NFCReaderUsageDescription` (localized string) once approved |
| `ios-app/Flint/Flint.entitlements` | `com.apple.developer.nfc.readersession.formats` — **only after entitlement approval** |

### 4.2 Non-negotiable behaviours

- `NFCNDEFReaderSession` (custom MIME `application/x-flint-nfc`), foreground only, one session.
- Reject wrong MIME, length ≠ 19, version ≠ 0x01, CRC mismatch, all-zero token.
- The token is returned to the UI; **no UID use, no writing, no registry, no session start**.
- Single-shot guard so `didDetectNDEFs` + `didInvalidateWithError` cannot both produce a result.
- A successful scan must render only a validated state — never "routine started".

### 4.3 Shared vectors that must pass

```
000102030405060708090a0b0c0d0e0f  ea  01000102030405060708090a0b0c0d0e0f00ea
101112131415161718191a1b1c1d1e1f  bf  01101112131415161718191a1b1c1d1e1f00bf
ffffffffffffffffffffffffffffffff  c2  01ffffffffffffffffffffffffffffffff00c2
00112233445566778899aabbccddeeff  ce  0100112233445566778899aabbccddeeff00ce
```
CRC-8/ATM known answer for `"123456789"` = **`0xF4`**. Source: `nfc-contract/payload-vectors.txt`
(Java and Kotlin already agree byte-for-byte; Swift is the untested third).

---

## 5. Exact commands for the Mac owner

### 5.1 Baseline (do this first — before any S4 code)

```sh
cd <copy-of>/nfc-contract/swift-conformance
swift --version
swift test 2>&1 | tee swift-baseline.txt
```
Expected: **27 tests, 0 failures**. If this fails, stop — the S2 contract is not Swift-clean and S4
must not build on it.

### 5.2 Then implement S4 on the Mac, and verify

```sh
cd ios-app
make ios-gen                 # XcodeGen from project.yml — never hand-edit Flint.xcodeproj
make ios-build               # unsigned simulator build
make ios-test                # existing + new unit tests
swift test                   # (in nfc-contract/swift-conformance) re-confirm contract parity
```

Report back: `swift --version`, `xcodebuild -version`, the `swift test` tail, `make ios-test` result.

---

## 6. Entitlement handoff (Account Holder only)

| Step | Action | Evidence to record |
| --- | --- | --- |
| 1 | Xcode → target **Flint** → Signing & Capabilities → add **Near Field Communication Tag Reading** | screenshot |
| 2 | Record the exact `com.apple.developer.nfc.readersession.formats` values written (`TAG`, `NDEF`, or both) | the array |
| 3 | If not selectable: submit an entitlement request modelling the Family Controls text already in `docs/store/ios/review-notes.md` | request reference + date |
| 4 | Confirm the portal App ID and the regenerated provisioning profile | portal screenshot |

**Do not** add the entitlement or the usage description before approval; **do not** claim approval
until the portal shows it. No signing identity, provisioning profile, or `project.yml` was changed.

---

## 7. Physical-device tests (all NOT RUN)

| # | Test |
| --- | --- |
| P-1 | Holder-tap on a real NTAG215 → validated token returned |
| P-2 | Cancel mid-scan → clean cancellation state, no crash |
| P-3 | Foreign NDEF (URL/text) → rejected, no URL opened |
| P-4 | Read error / tag removed mid-read → failure state |
| P-5 | Unsupported hardware (iPad, older iPhone) → honest unavailable state |
| P-6 | Reader session unavailable (e.g. another session or system state) → honest state |
| P-7 | Screen backgrounded mid-scan → session invalidated correctly |

---

## 8. Git integrity

| Check | Result |
| --- | --- |
| Worktree | `feat/nfc-phase1-s2` @ `491afca`, **0 commits ahead** |
| Original checkout | **49 / 9 / 16 — unchanged** |
| `ios-app/**` | **unchanged** (0 files added, modified, deleted) |
| `android-app/**` | **unchanged** by this phase |
| Research docs and untracked files | preserved |
| Commits / pushes / resets / cleans / stashes / amendments | **none** |

---

## 9. Blockers before S5

| # | Blocker |
| --- | --- |
| B-1 | **No macOS/Xcode/Swift on the execution host** — S4 cannot be implemented or verified here |
| B-2 | Swift baseline of the 27-method contract package has never run |
| B-3 | Apple NFC entitlement unverified and unrequested (Account Holder action) |
| B-4 | `NFCReaderUsageDescription` not yet in `project.yml` (must follow approval) |
| B-5 | iOS physical-device validation of Core NFC requires an iPhone XS+ on a Mac host |

---

## 10. What I need from you

1. **Run S4 on the Mac host** (recommended), using §5.1 → §5.2; I can then review the results and
   the diff, or
2. explicitly authorise writing the iOS implementation **unverified** in this worktree, accepting
   that it cannot be compiled here and may break the owner's next `make ios-gen` build.

Until one of those happens, S4 remains **not started**, and S5 must not begin.
