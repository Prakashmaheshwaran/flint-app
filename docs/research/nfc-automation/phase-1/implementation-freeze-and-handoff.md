# Implementation freeze and validation handoff — NFC Phase 1

# IMPLEMENTATION FROZEN — SOFTWARE VALIDATION MOSTLY COMPLETE — PHYSICAL DEVICE VALIDATION PENDING

---

## 1. Freeze declaration

The NFC Phase 1 implementation on branch `feat/nfc-phase1-s2` is frozen as of this document.
No production NFC source may change except under the rules in §4.

Nothing was committed, pushed, merged, reset, cleaned or stashed to produce this freeze.

## 2. Frozen identity

| Item | Value |
|---|---|
| Worktree | `C:\Users\diino\Desktop\Contributions\flint-nfc-phase1` (dedicated NFC worktree) |
| Branch | `feat/nfc-phase1-s2` |
| HEAD | `491afca3d4121f48eda0c94f1992b89264a8daa0` (`491afca`) |
| Commits ahead of base | **0** — the feature lives entirely in the working tree |
| Working tree | 208 entries (`git status --porcelain -uall`); all pre-existing feature work, remediation files and QA artefacts preserved |
| Primary checkout | `flint-app` @ `feat/streaks-experience`, `49 / 9 / 16` — **untouched** |

### Frozen file hashes (SHA-256, first 12)

| File | Hash |
|---|---|
| `core-nfc/.../NfcBase64Url.kt` (new) | `6142F88205AD` |
| `core-nfc/.../NfcTagRegistry.kt` | `FED7F92043AF` |
| `feature-nfc/.../NfcForegroundReader.kt` | `9DDA1CF50D4F` |
| `Flint/Features/NFC/NfcScanModel.swift` | `5F6AA2645E23` |
| `FlintCore/.../FlintNfcRegistration.swift` | `9D5B70DF29DE` |
| `FlintCore/.../FlintNfcSessionStarter.swift` | `6F2BDC27CE2B` |
| `Tests/FlintNfcRegistryTests.swift` (new) | `B90E1EE8E78E` |
| `Tests/FlintNfcSessionStarterTests.swift` (new) | `765A55513CB0` |

### Protocol files — unchanged since the audit (must stay so)

| File | Hash |
|---|---|
| `core-nfc/.../NfcPayload.kt` | `EF2C377C7019` |
| `FlintCore/.../FlintNfcPayload.swift` | `CA57E843EE44` |

## 3. The five HIGH findings — still fixed

| ID | Fix present | Evidence | Status |
|---|---|---|---|
| A-01 | `NfcBase64Url` replaces `java.util.Base64`; no production use remains | **123 tests, 0 failures**, incl. 6 new codec/format tests | Fixed and executed |
| A-02 | Reader callback posts to the main looper, gate re-checked, posts cleared on dispose | Compiles; lint clean; no behavioural test | Fixed, source-verified |
| I-01 | `nfcSession.begin()` | No `start(queue:)` anywhere | Fixed, source-verified |
| I-02 | `write` is instance-bound to `self.defaults` | No static suite lookup; 6 tests written | Fixed, source-verified |
| I-03 | Exhaustive 19-case `refusalMessage`; cancellation distinct | No `default` in the switch | Fixed, source-verified |

Independent reviewer verdict on all five: **PASS**, no new HIGH/CRITICAL defect.

## 4. Permitted future changes (only these)

1. **Compiler-required corrections** that the first Xcode build proves necessary.
2. **Defects reproduced on physical Android or iOS hardware**, with a recorded reproduction.
3. **Verified security or data-integrity defects**, with evidence.

Any such change must: touch the smallest possible surface, keep the protocol and engine untouched,
add or update a regression test where feasible, and be recorded against the testing evidence.

**Prohibited while frozen:** refactors, redesigns, new features, protocol changes, engine/safety
changes, dependency additions, cleanup of the D-07 metadata (still intentionally deferred), and any
change made "for tidiness".

## 5. Android physical-testing handoff

### Prerequisites

- Android 8+ phone with **working NFC** (the CPH2467 in hand exposes none — it cannot be used).
- **5 × NTAG215**: happy path; one pre-written foreign record; one read-only (sacrificed); one for
  interrupted/unverified write; one for cross-device.
- Accessibility service ON (or explicitly record that you are testing the backup path).
- A saved group `QA-Group-A` with ≥2 apps; a websites-only group if constructible.
- Screen lock enabled.

### Build and install

```powershell
$adb = "$env:LOCALAPPDATA\Android\Sdk\platform-tools\adb.exe"
Set-Location 'C:\Users\diino\Desktop\Contributions\flint-nfc-phase1\android-app'
.\gradlew.bat --project-cache-dir 'D:\flint-gradle-cache' :app:assembleDebug --offline
& $adb install -r 'app\build\outputs\apk\debug\app-debug.apk'
& $adb shell am start -n com.flint.peakfocus/.MainActivity
```

### First sequence (stop if step 1 or 2 fails)

1. Program a blank NTAG215 → expect **"Sticker written. Name it below."**
2. Read it with a second phone → expect `application/x-flint-nfc`, 19 bytes, `01 … 00 … crc`.
3. Register it against `QA-Group-A`.
4. Tap it with Flint open → session starts, named with the alias.
5. Open a blocked app from the group → it must be blocked.
6. Force-stop, relaunch, tap again → registrations persist, session starts.

Then run the full **44 cases** in `android-ntag215-checklist.md` (sequence and detail in
`android-physical-execution-plan.md`).

### Expected outcomes worth calling out

| Case | Expected |
|---|---|
| Interrupted write (A-08) | Refusal "moved away before it finished" — never a clean success |
| Unverifiable read-back (A-09) | **"written, but it couldn't be confirmed"** — never "Sticker written." |
| Occupied sticker (A-05) | Refused; the existing record is intact |
| Read-only sticker (A-06) | Refused; no write attempted |
| Deleted group (D-01) | "selection no longer exists" and **no fallback** |
| Duplicate tap (B-05/B-06) | One session; second "already handled" |
| Locked screen (C-02) | Nothing happens |

### Evidence capture per case

Record: phone model, Android version, app build, tag batch, timestamp; a screen recording for
trigger/lifecycle cases; a token prefix before/after; a tag dump for programming cases. A row is
PASSED only with evidence — never from memory.

## 6. iOS Mac/Xcode handoff

### Prerequisites

- macOS 13+, Xcode 15+, XcodeGen, Swift 5.9+.
- Apple Account Holder grants `com.apple.developer.nfc.readersession.formats` for
  `com.flint.peakfocus`; record the exact array (`NDEF` suffices — the token is the identity).
- Profile regenerated and installed; team supplied in the untracked `Signing.local.xcconfig`.
- A physical iPhone 12 for the device leg (Simulator has no NFC).

### Commands, in order

```sh
# 1. Contract baseline — expect 27 tests, 0 failures
cd nfc-contract/swift-conformance
swift --version
swift test 2>&1 | tee swift-baseline.txt

# 2. Generate, build, test — expect 43 iOS tests in total
#    FlintNfcPayloadTests 7 · FlintNfcRegistryTests 6 · FlintNfcSessionStarterTests 3 · conformance 27
make ios-gen
make ios-build
make ios-test

# 3. Usage string must be in the built plist
plutil -p "$(find ~/Library/Developer/Xcode/DerivedData -name 'Flint.app' -maxdepth 6 | head -1)/Info.plist" \
  | grep NFCReaderUsageDescription

# 4. Entitlement must be embedded in the signed app
codesign -d --entitlements :- <path>/Flint.app | grep readersession
```

### Expected outcomes

- 27/27 conformance, 43 iOS tests total.
- `NFCReaderUsageDescription` present with the agreed copy.
- `readersession.formats` present in the signed entitlements.
- On the iPhone 12: Settings → **NFC tags** → **Scan a tag** opens the iOS sheet; an
  Android-programmed sticker is read and offers registration; scanning again starts the saved focus.

### Known compile risks for the first build

`didDetectNDEFs` vs `didDetect:` conformance; `@testable import FlintCore` in the two new test files;
one test asserting `UserDefaults(suiteName: "")` returns `nil`. Each is a one-line correction if it
bites — permitted under §4(1), and must be reported.

### Evidence to return

`swift-baseline.txt`; the `xcodebuild test` result bundle and counts; the exact granted entitlement
array; verbatim compile diagnostics; the completed `ios-device-checklist.md`.

## 7. Completed vs pending

**Completed software validation (executed):**

- `:core:core-nfc:test` → **123 tests, 0 failures** (forced re-execution).
- `:core:core-datastore:test` → 344 tests, 3 known baseline failures; NFC storage suites 4/0 and 6/0.
- `:feature:feature-blocklist:test` → 269 tests, 1 known JDK failure.
- Debug and release builds; feature lint clean (1 pre-existing warning).
- Release artefact isolation re-verified: simulator absent from manifest and dex; payload MIME present.
- Emulator QA: full refusal matrix behaved correctly; a real session started through the production
  coordinator (synthetic payloads only).
- Protocol parity and safety invariants re-verified after remediation.

**Pending — physical / Apple environment:**

- Every NFC read and write on real hardware (Android 44 cases, iOS 27 cases).
- Reader-mode delivery, write read-back, interrupted writes, locked-screen behaviour.
- Cross-device Android→iOS exchange.
- iOS compilation, 43 tests, signing, entitlement embedding, installation.

## 8. Evidence and report index

`docs/research/nfc-automation/phase-1/` (40 documents) — the audit chain in order:

- `cross-platform-nfc-comprehensive-audit.md` — the five HIGH findings
- `cross-platform-nfc-remediation-report.md` — the fixes and their evidence
- `final-software-validation-report.md` — fresh execution results
- `android-ntag215-checklist.md` / `android-physical-execution-plan.md` — the 44 Android cases
- `ios-device-checklist.md` — the iPhone 12 cases
- `ios-mac-handoff.md` / `account-holder-mac-handoff.md` — Mac and entitlement procedure
- `environment-findings.md` — the two pre-existing failures, isolated from NFC
- Historical: S1, S1.1, S3, S4, D-07, acceptance and gate reports — preserved unmodified

## 9. Change control

Any post-freeze edit must be recorded as: finding → evidence → minimal fix → test → re-verification,
and appended to `final-software-validation-report.md` rather than rewriting history. The frozen
hashes in §2 are the reference; a hash change without a recorded reason means the freeze was broken.

**Final status: IMPLEMENTATION FROZEN — SOFTWARE VALIDATION MOSTLY COMPLETE — PHYSICAL DEVICE VALIDATION PENDING.**
