# Mac handoff for the Account Holder

You are the only person who can unblock the iOS half of NFC Phase 1. Three things are yours alone:
the **Apple entitlement**, the **provisioning profile**, and the **Mac build/test run**.
The engineer-facing detail lives in `ios-mac-handoff.md`; this sheet is what you actually do.

Nothing below has been executed. No entitlement has been requested. No iOS build exists.

---

## 1. Decide and grant the entitlement (do this first)

**App ID:** `com.flint.peakfocus`

1. Open [developer.apple.com](https://developer.apple.com) → **Certificates, Identifiers & Profiles**
   → **Identifiers** → `com.flint.peakfocus`.
2. Look for **Near Field Communication Tag Reading**.
   - **Present / enabled** → note it, go to step 3.
   - **Absent** → tick it and save. If it cannot be ticked, request the entitlement and record the
     request reference and date.
3. In **Xcode**, target **Flint** → **Signing & Capabilities** → **+ Capability** → *Near Field
   Communication Tag Reading*. This writes:

   ```xml
   <key>com.apple.developer.nfc.readersession.formats</key>
   <array>
       <string>NDEF</string>
   </array>
   ```

4. **Record the exact array Xcode writes.** This is the single most important line in this document.
   - `NDEF` is **sufficient** — the sticker token is the identity, not the tag UID.
   - `TAG` would additionally expose the UID, which Flint deliberately treats as a non-secret hint.
     Do not request `TAG` unless you are told there is a reason.

**Do not** hand-edit `ios-app/Flint/Flint.entitlements`. The capability must come from the portal, or
the profile and the entitlement will disagree at install time.

## 2. Regenerate the provisioning profile

1. After the App ID changes, open **Profiles** → edit (or recreate) the profile used for development.
2. Download it and install it (double-click), or let Xcode manage signing.
3. Confirm the profile actually contains the NFC format entry:

   ```sh
   security cms -D -i ~/Library/MobileDevice/Provisioning\ Profiles/<profile>.mobileprovision \
     | plutil -p - | grep -A3 readersession
   ```

   No output = the profile is stale. Regenerate before building.

## 3. Prove the shared contract (before any app build)

On the Mac, in the frozen tree:

```sh
cd nfc-contract/swift-conformance
swift --version            # 5.9+
swift test 2>&1 | tee swift-baseline.txt
```

**Expect 27 tests, 0 failures.** If this is not green, stop: the Swift contract disagrees with
Java/Kotlin and the app ports it.

## 4. Build and test the app

```sh
make ios-gen        # XcodeGen: project.yml -> Flint.xcodeproj
make ios-build      # app + 4 extensions, simulator, no signing
make ios-test       # unit tests on the first available iPhone simulator
```

**Expect `FlintNfcPayloadTests`: 7 tests, 0 failures.**

Known risk: the iOS NFC sources have **never been compiled** — seven compile-level defects were
already found and fixed by reading alone. Expect the first build to surface more. Send the exact
diagnostics; do not "fix" by deleting NFC code.

**One specific check:** `ios-app/Packages/FlintCore/Sources/FlintCore/FlintNfcRegistration.swift`,
`reassign` and `setEnabled` must use `var current = try loadAll()` (a `let` there was a blocker).
That correction is **fixed but unverified** — your first build verifies it.

## 5. Confirm the usage description

```sh
plutil -p "$(find ~/Library/Developer/Xcode/DerivedData -name 'Flint.app' -maxdepth 6 | head -1)/Info.plist" \
  | grep NFCReaderUsageDescription
```

Expected: *"NFC reading lets Flint start a focus session when you tap one of your own focus tags."*
An app that opens a reader session without this string is terminated by iOS.

## 6. Device check (only after 3–5 pass)

The Simulator has no NFC. Install on a real iPhone signed with the granted profile, then follow
`ios-device-checklist.md`. The first three things to confirm:

1. Settings → **NFC tags** exists.
2. **Scan a tag** opens the iOS NFC sheet.
3. Holding an Android-programmed sticker reads it and offers registration.

## What to send back

| # | Item |
|---|---|
| 1 | The exact `com.apple.developer.nfc.readersession.formats` array granted (or the request reference) |
| 2 | `swift-baseline.txt` — pass/fail counts (expect 27/0) |
| 3 | `xcodebuild test` result bundle path + NFC test counts (expect 7/0) |
| 4 | Any compile diagnostics, verbatim |
| 5 | The completed `ios-device-checklist.md` |

Until 1–3 are green, iOS is **unbuilt**, not "done". Nothing in this repository claims otherwise.
