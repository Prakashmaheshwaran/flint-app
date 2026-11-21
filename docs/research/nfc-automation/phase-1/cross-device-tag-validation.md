# Cross-device tag validation — Android ⇄ iOS

How a sticker written by Android is proven on iOS. **Nothing here has been run.**

## The asymmetry you must plan around

| Capability | Android | iOS |
|---|---|---|
| Read a Flint tag | yes | yes |
| **Write** a Flint tag | **yes** (`NfcTagWriter`) | **no** — not implemented in Phase 1 |
| Local registration | yes | yes |
| Registry shared between devices | **no** — local only, by design | **no** |

So **Android is the producer** for Phase 1. An iOS-only user cannot create a sticker; they need an
Android phone or a third-party NDEF writer. That is recorded as limitation **L-01**, not a defect to
fix during the freeze.

## What "the same tag" means

A programmed sticker must carry exactly one NDEF record:

| Field | Value |
|---|---|
| Type name format | `media` |
| Type | `application/x-flint-nfc` (23 ASCII bytes) |
| Payload | 19 bytes: `01` + 16-byte token + `00` flags + CRC-8/ATM |
| Extra records | none (Flint writes a single record) |

If both platforms decode the same 19 bytes to the same 32-character token, the contract holds.

## Prerequisites

1. iOS build green (`account-holder-mac-handoff.md` steps 3–5).
2. `com.apple.developer.nfc.readersession.formats` granted, with a profile that contains it.
3. At least one **Android-programmed** sticker, token recorded (first 8 hex characters is enough for
   identification; keep the full value in the test log).
4. A third-party NFC dump app on either phone, for independent bytes.

## Procedure

| ID | Step | Expected | Evidence |
|---|---|---|---|
| X-01 | Program sticker on Android (case A-01), record the token | Token `T`, 19 bytes | Android UI + dump |
| X-02 | Read the sticker with a third-party dump app | MIME + 19 bytes identical to X-01 | Screenshot/dump |
| X-03 | Open iOS → Settings → NFC tags → **Scan a tag** → hold the sticker | iOS reads the record; reports **"not registered on this device"** and offers the registration form | Screen recording |
| X-04 | Confirm the iOS form shows token `T` | Same 32-hex token as X-01 | Screenshot |
| X-05 | Register on iOS with alias + a focus | Row appears | Screenshot |
| X-06 | Scan again | The focus starts, named with the alias | Recording |
| X-07 | Register the same sticker on Android with a **different** alias and focus | Both devices hold their own registration for `T` | Screenshots |
| X-08 | Tap on Android, then on iOS | Each starts **its own** saved focus — registries are not synced | Recordings |
| X-09 | Program a second sticker on Android with the same alias but a new token | Different token, independent registrations | Token list |

## Expected results, and what would be a defect

| Observation | Meaning |
|---|---|
| iOS says "Not a Flint tag" for an Android-programmed sticker | **Defect or mismatch.** Check (a) the MIME bytes, (b) whether another record precedes it, (c) that the payload is 19 bytes |
| iOS reads it but the token differs | **Serious** — CRC or layout divergence; stop and compare byte dumps |
| iOS reads the token but refuses to register | Check the target focus gate; a missing/ambiguous focus is refused by design |
| Android reads an iOS-registered sticker as unregistered | **Expected** — registries are device-local |
| Either platform starts the *other* device's focus | Impossible by design; if seen, treat as a privacy defect |

## Things that cannot be tested yet

| Item | Why |
|---|---|
| "iOS-programmed → Android" (checklist F-02) | iOS has no writer in Phase 1 |
| Cross-device alias/registry sync | Not a feature; registries are local by design |
| Tag replacement / re-programming on iOS | Same reason as F-02 |

## Failure capture

If any row fails, capture: the full token from both sides, the raw 19 bytes from a dump app, the iOS
console log line for the NDEF payload, and the exact message shown. A cross-platform mismatch is a
**contract** finding — the highest-severity class in this project — and must be reported before any
code changes.
