# iOS physical-device validation checklist

**Status: NOT RUN.** No supported iPhone and no NTAG215 were available, and the app has never been
compiled. Nothing here can be attempted until `ios-mac-handoff.md` steps 1–4 are green.

## Preconditions (all must be true before row 1)

| # | Precondition | Status |
|---|---|---|
| 0-1 | `swift test` in `nfc-contract/swift-conformance` → 27/27 | BLOCKED BY ENVIRONMENT |
| 0-2 | `make ios-build` succeeds | BLOCKED BY ENVIRONMENT |
| 0-3 | `make ios-test` runs `FlintNfcPayloadTests` → 7/7 | BLOCKED BY ENVIRONMENT |
| 0-4 | `com.apple.developer.nfc.readersession.formats` granted for `com.flint.peakfocus` | REQUIRES ACCOUNT HOLDER |
| 0-5 | Fresh provisioning profile containing that entitlement | REQUIRES ACCOUNT HOLDER |
| 0-6 | Build signed with that profile installs on the iPhone | REQUIRES PHYSICAL DEVICE |
| 0-7 | `NFCReaderUsageDescription` present in the built Info.plist | BLOCKED BY ENVIRONMENT |

If any precondition fails, stop: a failure after 0-6 cannot be attributed to the NFC code.

## Scope note — iOS does not program tags in Phase 1

iOS **reads and registers** Flint tags; it does not write them. Programming is implemented on Android
(`NfcTagWriter`). Tags for iOS testing must therefore be programmed on an Android phone or with a
third-party NDEF writer using the approved payload:

- MIME `application/x-flint-nfc`
- 19 bytes: `01` + 16-byte random token + `00` + CRC-8/ATM over bytes 0–17 (poly 0x07, init 0, no
  reflect, xorout 0)

Record which method was used; a third-party writer that appends extra records is not representative.

## A. Scan and register

| # | Case | Expected | Evidence | Outcome |
|---|---|---|---|---|
| A-01 | Settings → NFC tags → **Scan a tag** → hold a Flint tag | Scan succeeds; "not registered on this device" appears with the registration form | Screen recording | NOT RUN |
| A-02 | Save with alias "Bedtime", a focus, 25 min, Easy | Row appears with alias and focus name | Screenshot | NOT RUN |
| A-03 | Scan the same tag again | It triggers (already registered) rather than offering the form | Recording | NOT RUN |
| A-04 | Scan a foreign tag (transport card) | "Not a Flint tag"; no URL opens, no crash | Recording | NOT RUN |
| A-05 | Cancel the scan sheet | Returns to ready; **nothing starts** | Recording | NOT RUN |
| A-06 | Let the 60 s timeout elapse | Returns to ready; **nothing starts** | Recording | NOT RUN |
| A-07 | Scan with the screen locked / app backgrounded | Reader does not run (foreground only) | Recording | NOT RUN |
| A-08 | Tap "Scan again" after a result | Previous result clears; a new scan starts | Recording | NOT RUN |

## B. Trigger

| # | Case | Expected | Evidence | Outcome |
|---|---|---|---|---|
| B-01 | Scan a registered tag with a valid focus | Session starts, named with the alias | Recording | NOT RUN |
| B-02 | Scan while a session is running | Refused by the session controller; existing session untouched | Recording | NOT RUN |
| B-03 | Scan with Screen Time / Family Controls authorization missing | Refused with the controller's reason, not a crash | Recording | NOT RUN |
| B-04 | Harder tag | The Harder wait applies exactly as a manual start | Recording | NOT RUN |
| B-05 | Scan the same tag twice within 2 s | One session; second says already handled | Recording | NOT RUN |
| B-06 | Disable the tag in the list, then scan | No session; "turned off" | Recording | NOT RUN |
| B-07 | Delete the focus a tag points to, then scan | "selection no longer exists"; **no fallback to another focus** | Recording | NOT RUN |
| B-08 | Reassign the tag, then scan | Starts the new focus only | Recording | NOT RUN |

## C. Management

| # | Case | Expected | Evidence | Outcome |
|---|---|---|---|---|
| C-01 | Edit alias only | Token, focus, duration, level, enabled unchanged | Before/after screenshot | NOT RUN |
| C-02 | Toggle enabled off, relaunch, check | Still off | Screenshot | NOT RUN |
| C-03 | Remove one tag | Only that tag disappears | Screenshot | NOT RUN |
| C-04 | Reset all tags → confirm | All NFC registrations gone; **focus rules and history untouched** | Screenshots | NOT RUN |
| C-05 | Airplane mode, scan + manage | Everything local still works | Recording | NOT RUN |

## D. Cross-device and privacy

| # | Case | Expected | Evidence | Outcome |
|---|---|---|---|---|
| D-01 | Tag programmed on Android → scan on iOS | Same token; registers and triggers normally | Dump + recording | NOT RUN |
| D-02 | Tag registered on Android, scanned on iOS | iOS says unregistered (registries are local, never synced) — by design | Screenshot | NOT RUN |
| D-03 | Watch the network during a scan and a trigger | No requests attributable to NFC | Proxy log | NOT RUN |
| D-04 | Inspect the tag row | Only a short token prefix is shown, never all 32 characters | Screenshot | NOT RUN |

## E. Accessibility

| # | Case | Expected | Evidence | Outcome |
|---|---|---|---|---|
| E-01 | VoiceOver on the NFC tags screen | Every control has a label and role; toggles announce state | Recording | NOT RUN |
| E-02 | Largest accessibility text size | No clipped controls | Screenshot | NOT RUN |

## Sign-off

Record iPhone model, iOS version, app build number, tag model, and how the tag was programmed. A row
is PASSED only with real device evidence. Do not infer device behaviour from a simulator run: the
Simulator has no NFC radio and no entitlement validation.
