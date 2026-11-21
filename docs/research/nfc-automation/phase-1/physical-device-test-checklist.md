# Physical-device validation — index

This file used to hold a single combined checklist. It is now split so each platform can be executed
and signed off independently:

| Platform | Checklist | Cases |
|---|---|---|
| Android + NTAG215 | **`android-ntag215-checklist.md`** | 44 (programming, trigger, lifecycle, groups, corrupt storage, cross-device, accessibility) |
| iPhone + NTAG215 | **`ios-device-checklist.md`** | 7 preconditions + 27 cases (scan, trigger, management, privacy, accessibility) |

**Status of every case in both files: `NOT RUN`.** No NFC-capable phone, no NTAG215, and no
supported iPhone were available. The Android emulator has no NFC (`FEATURE_NFC=false`, no `nfc`
service), so emulator or debug-simulator output is synthetic and never satisfies a row.

## Rules that apply to both

1. **Never lock a sticker.** Flint contains no lock operation; do not use a third-party writer to do
   it during testing.
2. Record each sticker's token prefix before and after, so a mix-up is detectable.
3. Hold the phone still through a whole write.
4. Emulator, simulator and debug-simulator evidence is labelled **synthetic** and never recorded as
   PASSED.
5. A FAIL must name the exact step and the observed message, and become a finding — never a silent
   retry.
6. A row is PASSED only with attached evidence (recording, screenshot, tag dump) from real hardware,
   plus phone model, OS version, tag model and app build.

## Cross-device note

Phase 1 programmes stickers on **Android only**. iOS reads and registers them. A tag for iOS testing
must therefore be programmed on an Android phone or by a third-party NDEF writer using the approved
payload (`application/x-flint-nfc`, 19 bytes, CRC-8/ATM). Record which method was used.
