# S4 — iOS native NFC implementation report (Agent B, source-only)

**Status: SOURCE COMPLETE — NOT BUILT, NOT TESTED. No Apple toolchain exists on the execution host.**
**This is not a completion report.** It records the files written or edited, the API assumptions they
rely on, and the verification gap the Mac owner must close before S4 can be called done.

Worktree: `C:\Users\diino\Desktop\Contributions\flint-nfc-phase1` · Branch `feat/nfc-phase1-s2` · Base
`491afca3d4121f48eda0c94f1992b89264a8daa0` · HEAD unchanged.

---

## 1. What changed in this session

### 1.1 Created (all new files; nothing pre-existing was rewritten)

| File | Purpose | Lines |
| --- | --- | --- |
| `ios-app/Packages/FlintCore/Sources/FlintCore/FlintNfcPayload.swift` | 19-byte `application/x-flint-nfc` codec: version/length/tokenBytes constants, CRC-8/ATM (poly 0x07, init 0, no reflect/xorout), `encode`/`decode` with fail-closed rejections, hex helpers, canonical token handling, Unicode scalar counting (D-19) | 132 |
| `ios-app/Packages/FlintCore/Sources/FlintCore/FlintNfcRegistration.swift` | Schema-2 registration record + `validate` (incl. uid-hint shape), App Group UserDefaults registry (`group.com.flint.peakfocus`, key `flint.nfc.tags`), count-based target resolver (0 → deleted, >1 → ambiguous), 2 s in-memory debounce, typed outcomes + user-facing copy | 350 |
| `ios-app/Packages/FlintCore/Sources/FlintCore/FlintNfcSessionStarter.swift` | `FlintNfcSessionStartPort` seam + `FlintNfcSessionStarter`: resolve → empty-check → `FlintSessionController.startBlockNow`, refuse with copy on failure | 69 |
| `ios-app/Flint/Features/NFC/NfcScanModel.swift` | `NfcScanModel` (NSObject/ObservableObject): availability probe, one `NFCNDEFReaderSession` lifecycle, 60 s scan timeout, delegate → coordinator, `@Published scannedTokenHex` | 129 |
| `ios-app/Flint/Features/NFC/NfcScanView.swift` | Scan screen: unavailable / ready / scanning / result states, typed outcome presentation | 150 |
| `ios-app/Flint/Features/NFC/NfcTagsView.swift` | Tag management screen: scanned-tag registration form (alias / target group / duration / break level), tag list rows, tag detail (edit alias, reassign group, duration, break level, enable, save, remove), scoped registry reset | 312 |
| `ios-app/Tests/FlintNfcPayloadTests.swift` | Shared vectors round-trip, CRC-8 KAT (`0xF4`), rejection matrix, token helper shapes, coordinator outcomes (disabled never triggers, malformed refuses, debounce) | 125 |

### 1.2 Edited (exactly the files the task allowed)

| File | Change | Lines |
| --- | --- | --- |
| `ios-app/Packages/FlintCore/Sources/FlintCore/FlintNfcRegistration.swift` | Added `Equatable & Sendable` to `FlintNfcTriggerOutcome`; split `handle` into in-flight-reserving `handle` + `evaluate`; kept decision order decode → debounce → lookup → enabled → target → empty → start | 350 |
| `ios-app/Flint/Features/NFC/NfcScanModel.swift` | Added `@Published scannedTokenHex` and the decode→canonical-token assignment in `didDetectNDEFs` | 131 |
| `ios-app/Flint/Features/NFC/NfcScanView.swift` | Replaced the invalid `Label("...", systemImage:)` initializers with `Image(systemName:)` + foreground style | 150 |
| `ios-app/project.yml` | Added `INFOPLIST_KEY_NFCReaderUsageDescription` under the host target `info.properties` | 222 |
| `ios-app/Flint/Features/Settings/SettingsView.swift` | Added one `NavigationLink` row → `NfcTagsView` (title "NFC tags", subtitle "Start a focus session from your own stickers") | 431 |

No existing iOS file outside the task's allow-list was touched; no Android file was touched by this
session; no git write commands were issued.

---

## 2. Exact API assumptions the new Swift relies on

| Assumption | Evidence | Risk |
| --- | --- | --- |
| `FlintSessionController.startBlockNow(selection:duration:breakLevel:name:source:origin:ownerID:requestID:expectedRevision:replacing:confirmed:)` with `source: FlintSessionSource = .manual`, `origin: FlintSessionOrigin` (has `.automation`) exists and is `throws -> FlintActiveSession` | `FlintSessionController.swift:565-577` | Low — signature read directly |
| `FlintSessionSource` has **no** `.nfc` case; NFC start uses `source: .manual` with `origin: .automation` | `FlintSessionLifecycle.swift:5-22` | Low — read directly |
| `BreakLevel` (`FlintCore`) has `.easy` / `.harder` / `.hardcore`; NFC tier uses `.easy` / `.harder` only | `FlintModel.swift:5-8`, `FlintNfcBreakLevel` | Low — read directly |
| `FlintSessionOrigin` has `.automation` alongside `.shortcut` / `.focusFilter` | `FlintSessionController.swift:98-102` | Low — read directly |
| `FlintAppGroup` is `Identifiable` and exposes `id`, `name`, `selection`, `itemCount` | `FlintAppGroup.swift` | Low — read directly |
| `FlintGroupStore.appGroupID = "group.com.flint.peakfocus"`, `loadAppGroups()` | `FlintGroupStore.swift:11,177` | Low — read directly |
| `FlintSessionController.startBlockNow` requires a finite duration for Easy (open-ended refused) | `FlintSessionController.swift:552-553,614-616` | Low — read directly |
| `FlintNfcRegistration` memberwise init has defaults for `enabled`/`createdAtMs`/`uidHintHex`/`schemaVersion` | declared in `FlintNfcRegistration.swift:40-42` | Low — read directly |
| `FlintNfcRegistry(suiteName:)` is failable; `add`/`reassign`/`setEnabled`/`remove`/`clear` signatures | `FlintNfcRegistration.swift` | Low — read directly |
| Design tokens used by new views exist: `FlintFont.text/display`, `FlintBrand.ember/danger/bone/mist/ground`, `FlintGroundBackground`, `FlintCard`, `FlintRow`, `FlintChevron`, `FlintHairline`, `EmberButtonStyle`, `ButtonStyle .plain`, `FlintPrivacyNote` | `FlintUI.swift:11-130,317-413` | Low — read directly |
| `FlintRow(title:subtitle:value:chevron:minHeight:)` convenience init exists | `FlintUI.swift:348-352` | Low — read directly |
| `confirmationDialog(_:isPresented:titleVisibility:actions:message:)` shape used | `SettingsView.swift:99-108` | Low — read directly |

### 1.3 Behavioural decisions carried into code

- Decision order (mirrors Android `NfcTriggerCoordinator.evaluate`): **decode → debounce → lookup →
  enabled → target resolve → empty selection → start**; in-flight reservation before evaluation; window
  recorded only when a start is attempted; fail closed.
- Malformed → `.refusedMalformed` (`"Not a Flint tag."`); unknown → `.noOpUnknown`; disabled →
  `.noOpDisabled`; deleted target → `.noOpDeletedTarget`; ambiguous → `.noOpAmbiguousTarget`;
  empty selection → `.refusedEmptySelection`; start refusal → `.refused(message)`; duplicate tap →
  `.refusedDuplicateTap` (`"This tap was already handled."`); started → `.started(alias)`.
- Debounce window 2 000 ms, per token, in-memory, monotonic clock injected, no sliding window.

---

## 3. Not done in this session (explicitly out of scope / unchanged)

- `ios-app/Flint/Flint.entitlements` — **NOT modified** (no `com.apple.developer.nfc.readersession.formats`).
- Any file outside the task's allow-list — none touched.
- `android-app/**`, `nfc-contract/**`, `docs/` other than this report — untouched.

---

## 4. Required before a scan can run (Apple side — Account Holder)

1. Enable **Near Field Communication Tag Reading** for App ID `com.flint.peakfocus` (Xcode capability
   or App Store Connect), recording whether `TAG`, `NDEF` or both were granted (open question U3).
2. Ensure the generated Info.plist carries the NFC reader usage description (added to
   `ios-app/project.yml` as `INFOPLIST_KEY_NFCReaderUsageDescription` this session; the Mac owner should
   confirm the regenerated `build/Flint-Info.plist` contains it under the `NSNFCReaderUsageDescription`
   key before the first scan — the app terminates without it).
3. Add `com.apple.developer.nfc.readersession.formats` to `Flint.entitlements` **only after** approval.

The entitlement was **not** added and no request was submitted.

---

## 5. Exact commands for the Mac owner (all unexecuted here)

```sh
cd <flint-app>/nfc-contract/swift-conformance && swift --version && swift test 2>&1 | tee swift-baseline.txt
cd <flint-app>/ios-app && xcodegen && xcodebuild -scheme Flint -destination 'platform=iOS Simulator' build \
  && xcodebuild -scheme Flint test -destination 'platform=iOS Simulator'   # incl. FlintNfcPayloadTests
```

Report back: toolchain versions, the Swift baseline (27 methods expected, 0 failures), the new test
result, and the regenerated Info.plist key.

---

## 6. Honest limits of this session's work

| Item | State |
| --- | --- |
| Swift compilation | **NOT EXECUTED** — Windows host, no Swift/Xcode/SwiftPM |
| New unit tests | **NOT EXECUTED** — source written against the shared vectors, not run |
| Runtime behaviour | **NOT VERIFIED** — no simulator, no device, no entitlement |
| CRC / NFC UID as authentication | **NOT CLAIMED** — token identity is not authentication; impact is tiered via break level |

### Remaining for S4 completion

1. Mac build + `FlintNfcPayloadTests` green.
2. `make ios-gen` → `make ios-build` / `make ios-test` on the Mac.
3. Entitlement approval + usage description confirmation in the regenerated Info.plist.
4. Physical device run (P-1 … P-7, T-01 … T-09, L-01 … L-08) per `physical-device-test-checklist.md`.

Nothing in this report may be read as a build or test result.

---

# Sprint review corrections (second pass)

The first draft of the iOS sources was reviewed line by line against the real SDK and app APIs.
**Seven defects were found and fixed.** None of them were caught by a compiler, because no compiler
exists on this host — which is exactly why the Mac build is not optional.

| # | Defect | Fix |
|---|---|---|
| 1 | `FlintNfcRegistry` declared `convenience init()` delegating to a **failable** designated init — a Swift error (`a non-failable initializer cannot delegate to 'init?'`). | Made it `convenience init?()`. |
| 2 | `FlintNfcSessionStarter.swift` did `import FlintCore` **from inside the FlintCore module**. | Removed. |
| 3 | `NfcScanModel` used `readSession.readingAvailable` — `readingAvailable` is a **type** property on `NFCNDEFReaderSession`. | `NFCNDEFReaderSession.readingAvailable`. |
| 4 | `NfcScanModel` compared `NFCNDEFPayload.type` (**Data**) to a **String** MIME, and optional-bound `payload`, which is non-optional `Data`. Missing `import Combine` for `ObservableObject`/`@Published`. Delegate method had a `completionHandler` parameter that no `NFCNDEFReaderSessionDelegate` method declares. | Compared via `String(data:encoding:)`, used `payload` directly, imported Combine, rewrote the delegate to the real `didDetectNDEFs` signature and routed every outcome through one handler. |
| 5 | **`NfcScanView` was unreachable.** The only entry point was Settings → `NfcTagsView`, which had no scan action, so no token could ever be obtained and registration was impossible. | Added a "Scan a tag" navigation link in `NfcTagsView`. |
| 6 | The row and detail view printed the **full 32-character token**. The Android code explicitly says the UI must not display a full token. | Added `shortToken()` (first 8 characters). |
| 7 | `FlintNfcPayloadTests` built fixtures with `Data("0100…".utf8)` — decoding a **hex string as UTF-8**, producing 38-byte payloads. Every one of those assertions would have failed on length rather than on the behaviour under test. | Added a `hexData()` helper and used it for all five fixture sites. |

A minor unused-value warning (`let session = try controller.startBlockNow…`) was also cleaned up so
the build does not fail under warnings-as-errors.

## Known parity difference, deliberately left

Android refuses a registration whose selection has **no apps** (`NfcTriggerCoordinator` checks
`group.apps.isEmpty()`), because `commitTimer` requires apps. iOS checks `itemCount == 0`, which
counts apps **and** categories **and** domains, so a domains-only or categories-only group is refused
on Android but attempted on iOS (where the session controller accepts such a selection).

This is a behavioural difference, not a safety hole: iOS still goes through
`FlintSessionController.startBlockNow`, which applies its own validation, and neither platform falls
back to another group. It should be reconciled when the two session pipelines are next touched — the
Android side is the narrower one, so aligning iOS to "apps required" would be the conservative fix.

