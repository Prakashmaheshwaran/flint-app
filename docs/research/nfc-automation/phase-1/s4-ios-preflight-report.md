# S4 iOS preflight — environment, project and entitlement verification

**Status: PREFLIGHT ONLY. No iOS source was added or changed. S4 was not implemented.**
Worktree `feat/nfc-phase1-s2` @ `491afca`, **0 commits ahead**; `ios-app` has **0 changes**;
original checkout unchanged (49 porcelain / 9 staged / 16 unstaged).

---

## 1. Environment verification — BLOCKED

| Check | Result |
| --- | --- |
| OS | **Microsoft Windows NT 10.0.26200** (not macOS) |
| Architecture | AMD64 |
| `xcode-select -p` / `DEVELOPER_DIR` | **empty** (no Xcode) |
| `xcodebuild` | **NOT FOUND** |
| `xcrun` | **NOT FOUND** |
| `swift` / `swiftc` / SwiftPM | **NOT FOUND** |
| `xcodegen` | **NOT FOUND** |
| `make` | **NOT FOUND** (so `make ios-gen` / `ios-build` / `ios-test` cannot run) |

Phases 1 and 2 cannot be completed on this host. Everything below is **static inspection**, not
execution.

## 2. Baseline Swift tests — NOT RUN

```bash
cd nfc-contract/swift-conformance
swift --version
swift test 2>&1 | tee swift-baseline.txt
```

**Not run: no Swift toolchain exists here.** Expected baseline is 27 XCTest methods
(`Tests/FlintNfcContractTests/FlintNfcContractTests.swift`), covering the four shared vectors, the
`0xF4` CRC known answer, corruption/truncation, Unicode scalars, debounce, registry and the O2
dual-field matrix. Until that suite runs green on a Mac, **the Swift third of the contract is
unproven** — Java and Kotlin already agree byte-for-byte.

## 3. iOS project findings (static)

| Item | Finding |
| --- | --- |
| Bundle prefix / App ID | `com.flint.peakfocus` (`project.yml:17`, host target `:55`) |
| Deployment target | **iOS 16.0** (`project.yml:18-19`) — Core NFC requires iOS 11/13, so available |
| Source inclusion | host target globs `sources: [- Flint, - GlanceShared]` (`:46`) — **new files under `Flint/` are picked up automatically**; no target edit needed for new sources |
| Info.plist | `GENERATE_INFOPLIST_FILE: "YES"` (`:60`) with an `info.properties` block → the usage string belongs in `project.yml`, **not** in a generated plist |
| Entitlements wiring | `CODE_SIGN_ENTITLEMENTS: Flint/Flint.entitlements` (`:59`) |
| Entitlements content | **only** `com.apple.developer.family-controls` and `com.apple.security.application-groups` — **no NFC key** |
| NFC usage string | **absent repo-wide** (search for `CoreNFC`, `NFCReaderUsageDescription`, `readersession` in `ios-app` → 0 matches) |
| Signing | `Config/Signing.xcconfig` holds **no team or identity**; owner-local `Signing.local.xcconfig` is untracked |
| App-group storage | `FlintGroupStore`, `group.com.flint.peakfocus`, keys `flint.selection`, `flint.sessions`, `flint.activeSession`, `flint.rules`, `flint.limits`, `flint.appGroups`, … |

**No architectural obstacle** to adding a foreground NFC feature: it would be new files under
`Flint/Features/NFC/` plus a `FlintCore` payload type, both additive.

## 4. Session execution integration point

| Element | Location |
| --- | --- |
| Session start authority | `FlintSessionController.startBlockNow(...)` — `FlintSessionController.swift:565` |
| Existing automation wrapper | `FlintShortcutsRunner.prepare` `:95`, `start` `:109` / `:118` |
| Target resolution precedent | `FlintShortcutsRunner.resolveSelection(for:)` `:85` — resolves an **app-group id** to a `FamilyActivitySelection`, falling back to the live selection |
| Source/origin enums | `FlintSessionSource` (`.shortcut`, …) and `FlintSessionOrigin.automation` |

S5 would route a scanned token through the same `prepare`/`start` path with a new
`FlintSessionSource` case and `origin: .automation` — exactly the Android shape, and the same place
`resolveSelection` proves group-id targeting is already idiomatic.

## 5. Apple entitlement status — **NOT VERIFIED, NOT APPROVED**

| Question | Status |
| --- | --- |
| Is `com.apple.developer.nfc.readersession.formats` present in the repo? | **No** |
| Has Apple approved it for `com.flint.peakfocus`? | **Unknown — unverified, and no request has been submitted** |
| Which values are granted? `TAG`, `NDEF`, or both? | **Unknown** |

**Required Account Holder action** (macOS + developer portal):

1. Xcode → target **Flint** → Signing & Capabilities → add **Near Field Communication Tag Reading**.
2. Record the exact array written to `com.apple.developer.nfc.readersession.formats`.
3. If not selectable: submit an entitlement request (model the text on the Family Controls request in
   `docs/store/ios/review-notes.md`), record reference and date.
4. Confirm the portal App ID and regenerated provisioning profile.

Why the answer matters but does not block the design: the token is authoritative, so **`NDEF` alone
is sufficient**; `TAG` additionally exposes the UID, which the design deliberately treats as a
non-secret hint only. No functional dependency on UID exists.

`NFCReaderUsageDescription` belongs in `ios-app/project.yml` under the host target's
`info.properties` (with `GENERATE_INFOPLIST_FILE: YES`), localized, and must be present before the
first scan or the app terminates.

## 6. Files S4 would need (plan only, nothing created)

| File | Change |
| --- | --- |
| `ios-app/Packages/FlintCore/Sources/FlintCore/FlintNfcPayload.swift` | 19-byte codec + CRC-8/ATM + typed result (no CoreNFC import) |
| `ios-app/Packages/FlintCore/Sources/FlintCore/FlintNfcAvailability.swift` | available / unsupported / temporarily unavailable |
| `ios-app/Flint/Features/NFC/NfcScanModel.swift` | `NFCNDEFReaderSession` lifecycle, single-shot guard |
| `ios-app/Flint/Features/NFC/NfcScanView.swift` | SwiftUI screen using the existing design system |
| `ios-app/Flint/Features/Settings/…` | one optional row (same pattern as the Android settings entry) |
| `ios-app/Tests/FlintNfcPayloadTests.swift` | shared vectors + KAT + rejection matrix |
| `ios-app/project.yml` | `NFCReaderUsageDescription` under `info.properties` |
| `ios-app/Flint/Flint.entitlements` | **only after approval** |

## 7. Blockers

| # | Blocker | Owner |
| --- | --- | --- |
| B-1 | **No macOS/Xcode/Swift toolchain** on this host → cannot build, test, or run iOS | Mac host |
| B-2 | **Swift contract baseline never executed** (27 tests) | Mac host |
| B-3 | **Apple entitlement unverified / unrequested** | Account Holder |
| B-4 | No physical iPhone for Core NFC validation | Mac host + device |

## 8. Is S4 authorized and technically ready?

- **Technically ready:** yes — deployment target is sufficient, sources are globbed, the session
  entry point and group-id resolution already exist, and the NFC contract is fixed and cross-checked
  in two other languages.
- **Executable here:** **no.** B-1 blocks every build/test gate, and B-3 gates any Release
  configuration.
- **Recommendation:** run S4 on the Mac. Start with the 27-method baseline (§2); if it is green,
  implement the additive files in §6 with the usage description added via `project.yml`, and hold the
  entitlement until the Account Holder reports the exact granted formats.

**No iOS source was changed. S5, cleanup, physical testing and release configuration remain untouched.**
