# iPhone 12 physical readiness audit — NFC Phase 1

Independent audit. **No source code was modified.** Everything below is either executed evidence or
explicitly labelled as source inspection.

---

## 1. Executive verdict

# `BLOCKED BY ENVIRONMENT`

Nothing can be built, signed, installed or scanned from this host. Two blockers are independent of
each other and both are mandatory:

1. **No macOS/Xcode/Swift** — the iOS target has never been compiled here, and no build artefact has
   ever existed in this worktree (`Flint.xcodeproj`, `ios-app/build`, `.build`, `*.ipa`,
   `*.xcresult`: all absent).
2. **The NFC entitlement is absent and has never been requested.** Even a perfect build would fail to
   open a reader session on a real iPhone.

The *source* is in good shape: the implementation is complete and coherent, and the audit found no
safety defect in the trigger path. So the accurate two-part statement is:

> **Source: ready for a Mac build attempt. Device: not ready — blocked on toolchain + entitlement.**

### The five questions

| Question | Answer |
|---|---|
| Can we build the current branch for iOS? | **No, not here.** No Xcode/Swift. Never built anywhere. |
| Can we install it on an iPhone 12? | **No.** No build, no team, no profile, no NFC entitlement. |
| Is Apple's NFC entitlement correctly configured? | **No.** `Flint.entitlements` has no `com.apple.developer.nfc.readersession.formats`; the portal state is unknown/unrequested. The *usage string* is configured correctly. |
| Can the app physically scan an NTAG215? | **Unknown — never executed.** Code path is correct by inspection; hardware is capable. |
| Can the scanned payload reach the session engine? | **By inspection, yes** — scan → coordinator → `FlintSessionController.startBlockNow`. Never executed. |

---

## 2. Git / worktree integrity

| Item | Value |
|---|---|
| Path | `C:\Users\diino\Desktop\Contributions\flint-nfc-phase1` ✅ intended worktree |
| Repo root | same (separate git worktree, not the primary checkout) |
| Branch | `feat/nfc-phase1-s2` ✅ |
| HEAD | `491afca`, **0 commits ahead** |
| Working tree | 201 entries with `-uall` (feature work + docs + `.qa-evidence/`); **9 iOS entries** (7 new NFC files, 2 modified: `project.yml`, `SettingsView.swift`) |
| Primary checkout | `flint-app` untouched (`49/9/16`) |

No checkout, switch, reset, clean, stash, rebase, commit or push was performed during this audit.

---

## 3. iPhone 12 hardware and API compatibility

| Question | Finding |
|---|---|
| Does iPhone 12 have the required NFC hardware? | **Yes.** iPhone 12 (A14) supports reader-mode NFC. Core NFC has shipped since iPhone 6s. |
| Does iPhone 12 run the deployment target? | **Yes.** Project targets **iOS 16.0**; iPhone 12 supports iOS 14 and later (16/17/18). |
| Is `NFCNDEFReaderSession` the right API? | **Yes** for reading an NDEF MIME record. It is the NDEF-specific session, not `NFCTagReaderSession` (which would be needed only for UID/ISO7816 access). |
| Foreground-only scanning? | **Yes.** A session is created only from `begin()` on the scan screen; there is no background task, no `UIBackgroundModes`, no `NFCReaderSession` retained outside the screen. |
| Background scanning accidentally added? | **No.** No `beginBackgroundTask`, no background modes in `project.yml`. iOS background tag reading is a system feature Flint does not register for. |
| Automatic URL opening? | **No.** No `openURL`, `UIApplication.shared.open`, `SFSafari`, or `WKWebView` anywhere in the NFC feature. Only the Flint MIME is honoured. |
| Cancellation handled safely? | **Yes.** `cancel()` invalidates; `didInvalidateWithError` returns to `.ready` and **never** produces a success outcome. |
| Timeout handled? | **Yes.** A 60 s task calls `cancel()` on the main queue; still no success. |
| Invalid / foreign tags? | **Yes.** A message with no Flint MIME sets `.refusedMalformed` ("Not a Flint tag."), never a success. |
| Read errors? | **Yes.** Delegate invalidation covers reader errors; state returns to ready. |

**Hardware compatibility ≠ application readiness.** The phone can do this; the app cannot yet be
installed on it.

---

## 4. Implementation inspection

### 4.1 Execution path (all 16 steps present)

| # | Step | Where | Verdict |
|---|---|---|---|
| 1 | NFC availability | `NfcScanModel.makeSession()`: `guard NFCNDEFReaderSession.readingAvailable` (type property) | PASS (source) |
| 2 | Session creation | `NFCNDEFReaderSession(delegate:queue:.main, invalidateAfterFirstRead: true)` | PASS (source) |
| 3 | Foreground lifecycle | `begin()` / `cancel()` / `clearResult()`; one session at a time (`state != .ready` returns) | PASS (source) |
| 4 | NDEF parsing | `didDetectNDEFs` → `handle(message:)` | PASS (source) |
| 5 | MIME validation | `record.typeNameFormat == .media && String(data: record.type, encoding: .utf8) == mimeType` | PASS (source) |
| 6 | Version / length | `FlintNfcPayload.decode`: length → version → token → CRC | PASS (source) |
| 7 | CRC-8/ATM | poly `0x07`, init `0`, no reflect, xorout `0` over bytes 0–17 | PASS (source) |
| 8 | Token extraction | `Decoded.token` → `canonicalTokenHex` | PASS (source) |
| 9 | Registry lookup | `FlintNfcRegistry.get(tokenHex:)` (exact key) | PASS (source) |
| 10 | Enabled check | `guard registration.enabled` | PASS (source) |
| 11 | Group resolution | `FlintNfcTargetResolver.resolve` count-based (0 / 1 / many) | PASS (source) |
| 12 | Empty / deleted | `.deleted` → refused; `.single` with `itemCount == 0` → refused | PASS (source) |
| 13 | Session engine | `FlintNfcSessionStarter` → `FlintSessionController.startBlockNow` | PASS (source) |
| 14 | Safety / commitment | Inside `startBlockNow`: `validateStartGate`, recovery gate, protection | PASS (source) |
| 15 | Result handling | `throws` → `.refused("Couldn't start the session. Nothing was changed.")`; success → `.started` | PASS (source) |
| 16 | UI feedback / cancel | Typed outcomes rendered; cancel returns to ready | PASS (source) |

### 4.2 Protocol parity with Android

| Field | Android | iOS | Match |
|---|---|---|---|
| MIME | `application/x-flint-nfc` | same constant | ✅ |
| Length | 19 | 19 | ✅ |
| `[0]` | `0x01` | `0x01` | ✅ |
| `[1..16]` | token | token | ✅ |
| `[17]` | flags, ignored | flags, ignored (returned but unused) | ✅ |
| `[18]` | CRC-8/ATM 0..17 | same | ✅ |
| Rejection order | length → version → zero token → CRC | length → version → zero token → CRC | ✅ |
| CRC check value | `123456789` → `0xF4` | asserted in `FlintNfcPayloadTests` | ✅ (test source, not executed) |

### 4.3 Security properties

| Property | Finding |
|---|---|
| UID as authentication | **No.** `uidHintHex` exists only as optional metadata, is validated for shape, and is never used for lookup, matching or authority (`FlintNfcRegistration.swift:37,63-66`). |
| CRC as authentication | **No.** CRC is a corruption check; the token is the identity and is explicitly documented as non-authenticating. |
| Fallback to the current/last selection | **None.** The only `first { }` in the NFC code is the registry lookup by exact token (`FlintNfcRegistration.swift:125`). Resolution is exact-id count-based; missing → refused. `FlintGroupStore.loadAppGroups()` returns `[]` on decode failure, which resolves to `.deleted` → refused. |

### 4.4 Findings from inspection

| ID | Sev | Finding | Impact |
|---|---|---|---|
| I-1 | MEDIUM | `FlintNfcSessionStarter` passes `source: .manual, origin: .automation` with no `requestID`, whereas the Shortcuts path passes `.shortcut`/`.shortcut` plus an idempotency token. `FlintSessionSource` has **no `.nfc` case**, so an NFC start is recorded in history/authority as **manual**. | Provenance/attribution only. No safety effect: `validateStartGate` is origin-agnostic except for `.focusFilter`, and protection gates still apply. |
| I-2 | LOW | Cancellation and the 60 s timeout both return to `.ready` with **no explicit "cancelled" message**; the scan outcome is simply empty. | UX ambiguity after cancelling. Not a safety issue (cancellation can never be success). |
| I-3 | LOW | If the App Group suite is unavailable, `FlintNfcRegistry()` returns nil, the coordinator is nil, and `handle` falls back to `.refusedMalformed` — a **valid** Flint tag would be reported as "Not a Flint tag". | Misleading copy in a rare failure mode; still fails closed. |
| I-4 | INFO | iOS does not program tags (Phase 1 scope). An iOS-only user needs an Android phone or a third-party NDEF writer. | Documented limitation **L-01**. |

---

## 5. Apple entitlement and signing status

| Item | Status | Evidence |
|---|---|---|
| `NFCReaderUsageDescription` | **CONFIGURED (source), unverified in a build** | `project.yml:62` `INFOPLIST_KEY_NFCReaderUsageDescription`; with `GENERATE_INFOPLIST_FILE: YES` this becomes the plist key. Must be confirmed with `plutil` after a build. |
| `com.apple.developer.nfc.readersession.formats` | **ABSENT** | `ios-app/Flint/Flint.entitlements` contains only `com.apple.developer.family-controls` and `com.apple.security.application-groups` |
| Bundle identifier | `com.flint.peakfocus` | `project.yml:55` |
| Entitlements wiring | `CODE_SIGN_ENTITLEMENTS: Flint/Flint.entitlements` | `project.yml:59` |
| NFC capability in the portal | **REQUIRES ACCOUNT HOLDER** — unknown, and no request is recorded anywhere in this tree | — |
| Provisioning profile contains NFC format | **REQUIRES ACCOUNT HOLDER** — no profile is in the repo; `Config/Signing.local.xcconfig` does not exist on this host | — |
| Signing team / identity | **REQUIRES ACCOUNT HOLDER** — `Config/Signing.xcconfig` deliberately contains no team or identity | — |
| Final signed app contains the entitlement | **UNKNOWN** | cannot be verified without a build |

**Note:** mentioning NFC in `project.yml` (the usage string) is **not** the entitlement. The app will
launch and show the NFC screen, but the first reader session will fail until
`com.apple.developer.nfc.readersession.formats` is granted and embedded.

---

## 6. Build and test results

| Check | Result |
|---|---|
| macOS | **ABSENT** (Windows NT 10.0.26200) |
| `xcodebuild`, `xcode-select` | **ABSENT** |
| `swift`, `swiftc`, `swiftpm` | **ABSENT** |
| `xcodegen` | **ABSENT** |
| `make`, `ruby`, `pod` | **ABSENT** |
| `xcrun`, `simctl`, `devicectl`, `ios-deploy`, `ideviceinfo` | **ABSENT** |
| iOS Simulator | **BLOCKED** (no Xcode runtime) |
| Connected physical iPhone | **BLOCKED** (no macOS host; nothing to pair with) |

**Executed commands and exit codes:** the checks above were run with `Get-Command`; every Apple tool
returned "not found". No build command was attempted, because attempting one without Xcode would
produce a synthetic failure rather than evidence.

**Expected tests, not executed:**

| Suite | Tests | Status |
|---|---|---|
| `nfc-contract/swift-conformance` | **27** (`test01`…`test27`, counted from source) | **BLOCKED BY ENVIRONMENT** |
| `ios-app/Tests/FlintNfcPayloadTests.swift` | **7** | **BLOCKED BY ENVIRONMENT** |
| Total | **34** | — |

### Test-coverage review (by reading the test source, not execution)

| Case | Covered? |
|---|---|
| Valid payload / shared vectors | ✅ 4 vectors |
| Wrong MIME type | ⚠️ **partial** — the coordinator/UI refuse it, but `FlintNfcPayloadTests` has no MIME-mismatch test; the MIME filter lives in `NfcScanModel`, which has **no tests** |
| Unsupported version | ✅ |
| Incorrect length | ✅ |
| Invalid CRC | ✅ |
| Invalid (all-zero) token | ✅ |
| Unknown token | ✅ |
| Disabled registration | ✅ |
| Deleted / missing group | ⚠️ **missing** — resolver deleted/ambiguous is untested in the iOS suite |
| Cancellation | ❌ **missing** — no test covers `didInvalidateWithError` / `cancel()` |
| Session safety rejection | ✅ via a stub port returning `.refused` |
| Duplicate scans (debounce) | ✅ |
| Reader lifecycle (`NfcScanModel`) | ❌ **no tests at all** |

That last row is the most important coverage gap: the **only** component that touches CoreNFC has zero
automated coverage, and it cannot have any without a simulator run.

---

## 7. Blockers

| # | Severity | Blocker | Exact resolution |
|---|---|---|---|
| B-1 | **BLOCKER** | No macOS/Xcode on this host | Run the audit's build/test steps on a Mac (13+, Xcode 15+). Commands: `cd nfc-contract/swift-conformance && swift test`, then `make ios-gen && make ios-build && make ios-test`. |
| B-2 | **BLOCKER** | NFC entitlement absent, never requested | Account Holder: portal → App ID `com.flint.peakfocus` → enable *Near Field Communication Tag Reading*; record the exact `readersession.formats` array; request it if not selectable. |
| B-3 | **BLOCKER** | No provisioning profile with the NFC format; no team configured | After B-2, regenerate the profile, install it, and confirm `security cms -D … \| grep readersession`. `Config/Signing.local.xcconfig` (untracked) must supply the team. |
| B-4 | **HIGH** | iOS source has never been compiled; 9 defects were already found by reading alone (including a blocker that mutated a `let` array) | First `xcodebuild` is the verification. Expect more diagnostics; report them, do not delete NFC code to make it compile. |
| B-5 | **HIGH** | Delegate conformance risk: the code implements the **deprecated** `readerSession(_:didDetectNDEFs:)` | If the SDK requires `readerSession(_:didDetect:)`, add it and forward to `handle(message:)`. Only a compiler can settle this. |
| B-6 | MEDIUM | `source: .manual` mislabels NFC starts (I-1) | Post-freeze: add a `.nfc` source case, or reuse `.shortcut`. **Requires authorisation** — not a device blocker. |

---

## 8. Step-by-step iPhone 12 test procedure

### Phase A — Mac (before touching the phone)

1. Copy the **whole worktree** (uncommitted + untracked), not a clean clone. Verify with
   `git rev-parse HEAD` → `491afca` and `git status --porcelain -uall | grep ios-app` → 9 entries.
2. `cd nfc-contract/swift-conformance && swift test` → expect **27/0**. Stop if red.
3. Grant the entitlement (B-2), regenerate the profile (B-3).
4. `make ios-gen` → `Flint.xcodeproj` appears; confirm `Flint/Features/NFC/*.swift` are in the target.
5. `plutil -p <built>/Info.plist | grep NFCReaderUsageDescription` → must print the string.
6. `make ios-test` on a simulator → expect **7/0** for `FlintNfcPayloadTests`.
7. Build for the device, signed with the NFC profile. Confirm the embedded entitlements:
   `codesign -d --entitlements :- Flint.app | grep readersession`.

### Phase B — iPhone 12

8. Install on the iPhone 12 (iOS 16+). Launch once.
9. **Settings → NFC tags** exists (it is a normal Settings row, no capability needed to render).
10. Obtain a sticker **programmed on Android** (iOS cannot program in Phase 1). Record its token.
11. Tap **Scan a tag**. iOS shows its NFC sheet. Hold the top of the phone to the sticker.
12. **Expected:** scan succeeds; the app says *"This sticker isn't registered on this device."* and the
    registration form appears with the token.
13. Name it, choose a focus, save.
14. **Scan again → expected:** the focus starts, named with the alias; the session appears on Today.
15. **Foreign tag (bank card, transport card) → expected:** *"Not a Flint tag."*, no URL opens.
16. **Cancel the sheet → expected:** returns to ready, nothing starts.
17. **Unregistered Flint tag → expected:** *"not registered"*, nothing starts.
18. **Disabled tag → expected:** *"turned off"*, nothing starts.
19. **Deleted focus → expected:** *"selection no longer exists"*, no fallback.
20. **Second scan within 2 s → expected:** *"This tap was already handled."*
21. Background the app and tap the sticker → **expected:** nothing (foreground-only).

**Do not lock any NTAG215.** Flint has no lock operation; do not use one to "secure" a test tag.

---

## 9. Verification checklist

| Layer | Status | Evidence |
|---|---|---|
| **Source verified** | ✅ | Full 16-step path read; parity table; no UID/CRC auth; no fallback; no background/URL/network |
| **Build verified** | ❌ | No Xcode; no artefact has ever existed (`Flint.xcodeproj`, `.build`, `*.app`, `*.ipa`, `*.xcresult` all absent) |
| **Signing verified** | ❌ | No team, no profile, no NFC entitlement; `Signing.local.xcconfig` absent |
| **Simulator verified** | ❌ | No iOS runtime installed |
| **Physical device verified** | ❌ | No iPhone paired; no scan has ever occurred |

---

## 10. What has NOT been tested

- Any Swift compilation of the app (34 tests never run).
- The `NFCNDEFReaderSessionDelegate` conformance against a real SDK.
- Whether `NFCReaderUsageDescription` lands in a generated Info.plist.
- Whether the entitlement is granted, embedded, or accepted by the portal.
- Any scan, on any device.
- Any physical NTAG215 read, on iOS or anywhere.
- The Android-programmed → iOS-read exchange.
- VoiceOver/Dynamic Type behaviour on the NFC screens.
- Whether `source: .manual` mislabelling matters to any downstream consumer.

**No physical result is claimed. No build result is claimed. No entitlement is claimed.**
