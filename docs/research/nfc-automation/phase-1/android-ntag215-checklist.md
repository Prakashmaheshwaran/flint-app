# Android NTAG215 physical validation checklist

**Status: NOT RUN.** No NFC-capable Android phone and no NTAG215 were available. Every row is
`NOT RUN` until a human performs it with real hardware. The Android emulator has no NFC
(`FEATURE_NFC=false`, no `nfc` service), so emulator or debug-simulator output never satisfies a row
here — label it synthetic.

## Materials

| Item | Requirement |
|---|---|
| Phone | Android 8+ with working NFC (AOSP or OEM) |
| Tags | 2 × NTAG215 (504 usable bytes), at least 1 blank |
| Extras | 1 tag that already holds a text/URL record; 1 tag you can make read-only; 1 deliberately corrupted Flint tag |
| Build | `:app:assembleRelease` or `assembleDebug` installed on the phone |

## Safety rules

1. **Never lock a tag.** Flint has no lock operation; do not use a third-party writer to do it.
2. Record each sticker's token prefix before and after every case, so a mix-up is detectable.
3. Hold the phone still through the whole write.
4. Do not test on a tag holding someone's data unless the case says so (P-05).

## A. Programming (the new path)

### Writer contract (what the code guarantees)

`NfcTagWriter` returns exactly one of four results, and the UI text is derived from it:

| Result | Meaning | User-visible |
|---|---|---|
| `Programmed` | Written **and** read back with a matching token | "Sticker written. Name it below." |
| `UnverifiedWrite` | Written but no positive read-back (mismatch, or the tag was discovered as `NdefFormatable` so its tech list predates formatting) | "Sticker written, but it couldn't be confirmed. Scan it once before relying on it." |
| `AlreadyFlint` | Carries a valid Flint record; not rewritten | "This sticker already has a Flint tag. Name it below." |
| `Refused` | Nothing written (locked, occupied, not NDEF, damaged Flint record, tag lost) | the refusal reason |

**A successful `format()` alone must never be reported as programming.** Only `verified == true`
produces `Programmed`; every other outcome is `UnverifiedWrite` or a refusal. Case A-09 exists to
prove that on hardware.

| # | Case | Expected | Evidence | Outcome |
|---|---|---|---|---|
| A-01 | NFC tags → **Program a new sticker** → tap a blank NTAG215 | Written, read back, form opens with alias empty | Screen recording + token prefix | NOT RUN |
| A-02 | Name it "Bedtime", choose focus G, 30 min, Easy → Save | Row appears with alias + focus name | Screenshot | NOT RUN |
| A-03 | Read the tag with a second phone/app | `application/x-flint-nfc`, 19 bytes, version `01`, flags `00` | Tag dump | NOT RUN |
| A-04 | Program the same sticker again | "already has a Flint tag"; token unchanged | Screenshot + dump | NOT RUN |
| A-05 | Program a tag holding a text/URL record | Refused "already holds other data"; **record intact** | Screenshot + re-read | NOT RUN |
| A-06 | Program a read-only tag | Refused "locked"; no write attempted | Screenshot | NOT RUN |
| A-07 | Program a tag with a damaged Flint record | Refused "damaged Flint record"; not overwritten | Screenshot + dump | NOT RUN |
| A-08 | Pull the phone away mid-write | "moved away before it finished"; no false success | Recording | NOT RUN |
| A-09 | Program a tag where read-back is impossible | Shows "written, but it couldn't be confirmed" (**not** a clean success) | Screenshot | NOT RUN |
| A-10 | Program 10 stickers in a row | 10 distinct tokens, no duplicates | Token list | NOT RUN |

## B. Trigger

| # | Case | Expected | Evidence | Outcome |
|---|---|---|---|---|
| B-01 | Tap a registered sticker with the app open on Today | Its focus starts; session named with the alias | Recording | NOT RUN |
| B-02 | Tap while another session runs | Refused by the engine; existing session untouched | Recording | NOT RUN |
| B-03 | Tap with accessibility or usage access off | Refused by the real prerequisite gate, with its reason | Recording | NOT RUN |
| B-04 | Harder tag: tap, then request a break | The Harder wait applies exactly as for a manual start | Recording | NOT RUN |
| B-05 | Tap twice within 2 s | One session; second says already handled | Recording | NOT RUN |
| B-06 | Hold the phone on the sticker 5 s | At most one start, no attempt loop | Recording | NOT RUN |
| B-07 | Tap an unregistered Flint sticker | "not registered on this device" | Recording | NOT RUN |
| B-08 | Tap a transport card / hotel key | Silently ignored, no crash | Recording | NOT RUN |
| B-09 | Tap a sticker with one corrupted payload byte | "Not a Flint tag" | Recording | NOT RUN |
| B-10 | Disable the tag, then tap | No session; "turned off" message | Recording | NOT RUN |
| B-11 | Remove the registration, then tap | No session; "not registered" | Recording | NOT RUN |

## C. Lifecycle

| # | Case | Expected | Evidence | Outcome |
|---|---|---|---|---|
| C-01 | Tap while the app is in the background | Nothing happens | Recording | NOT RUN |
| C-02 | Tap while the screen is locked | Nothing happens | Recording | NOT RUN |
| C-03 | Toggle NFC off in Quick Settings while the app is open | Reader disables; "NFC is turned off" | Recording | NOT RUN |
| C-04 | Toggle NFC back on | Reader re-arms without leaving the screen | Recording | NOT RUN |
| C-05 | Navigate away and back | Reader re-arms; no duplicate session | Recording | NOT RUN |
| C-06 | Rotate / recreate the Activity | Reader re-arms on the new Activity; tap still works | Recording | NOT RUN |
| C-07 | Force-stop and relaunch | Registrations intact; tap works | Recording | NOT RUN |
| C-08 | Reboot the phone | Registrations intact; tap works | Recording | NOT RUN |
| C-09 | Reinstall the app | Registrations gone (local-only); stickers still carry payloads and re-register | Recording | NOT RUN |
| C-10 | Open NFC tags screen, do **not** press scan, tap a sticker | **Nothing happens** (known limitation F-02: no owner holds the reader there) | Recording | NOT RUN |
| C-11 | Lock the phone, unlock it, and tap a sticker **before** opening Flint | Nothing happens; no session, no Flint notification | Recording | NOT RUN |

## D. Targets and groups

| # | Case | Expected | Evidence | Outcome |
|---|---|---|---|---|
| D-01 | Delete the focus a tag points to, then tap | "selection no longer exists"; **no fallback to another focus** | Recording | NOT RUN |
| D-02 | Rename the focus, view the tag row | Row shows the new name; alias unchanged | Screenshot | NOT RUN |
| D-03 | Reassign to another focus, then tap | Starts the new focus only | Recording | NOT RUN |
| D-04 | Reassign to a focus with no apps | Refused with a clear reason | Screenshot | NOT RUN |
| D-05 | Two focuses with the same id (if constructible) | Refused as ambiguous; nothing starts | Screenshot | NOT RUN |

## E. Corrupt state and storage

| # | Case | Expected | Evidence | Outcome |
|---|---|---|---|---|
| E-01 | Corrupt the `nfc_tags_v1` value (debug build) then open NFC tags | "couldn't be loaded. Nothing was deleted." | Screenshot | NOT RUN |
| E-02 | From E-01, press Reset NFC tags → confirm | Registry cleared; **rules and history untouched** | Screenshot + rules list | NOT RUN |
| E-03 | From E-01, tap a previously registered sticker | No session; nothing silently rebound | Recording | NOT RUN |

## F. Cross-device contract

| # | Case | Expected | Evidence | Outcome |
|---|---|---|---|---|
| F-01 | Tag programmed on Android → read on iOS | Same 19 bytes; iOS asks to register it (registries are device-local) | Dump + screenshots | NOT RUN |
| F-02 | Tag programmed on iOS → read on Android | Same | Dump + screenshots | NOT RUN |

## G. Accessibility

| # | Case | Expected | Evidence | Outcome |
|---|---|---|---|---|
| G-01 | TalkBack on the NFC tags screen | Every control announces label + role; switch announces on/off | Recording | NOT RUN |
| G-02 | Font scale 200% | No clipped controls on the management screen | Screenshot | NOT RUN |

## Sign-off

A row is PASSED only with attached evidence from a real phone and a real sticker. Record the phone
model, Android version, tag model, and app version with the evidence. Any FAIL must name the exact
step and the observed message, and be attached to a new finding rather than silently retried.
