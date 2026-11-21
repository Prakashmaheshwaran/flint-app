# Android emulator / debug-simulator validation — this sprint

## Status: NOT RUN in this sprint

| Attempted | Outcome |
|---|---|
| Emulator NFC | **Impossible.** The available AVD has no NFC: `FEATURE_NFC=false` and no `nfc` system service. This is a property of the image, not a configuration mistake. |
| Debug simulator run on a booted device | **Not run.** No emulator/device was attached for this sprint, and the host had under 0.5 GB free on C: after the release build — booting an AVD would have failed. |
| Release artefact isolation | **Run and passed** (see below). |

## What the debug simulator is, and what it proves

`android-app/app/src/debug/kotlin/com/flint/peakfocus/debug/NfcSimulatorActivity.kt` lives in the
**debug source set only**. It:

- uses the real `DataStoreNfcTagStore` (`nfc_tags_v1`),
- uses the real `NfcTriggerCoordinator`,
- uses the real `NfcSessionStarter` (`commitTimer`),
- feeds it synthetic payloads through the production decode path.

So an emulator run through it is evidence about **orchestration and the session bridge only**. It is
**synthetic**: it never touches a radio, a tag, NDEF, or Android's reader-mode delivery. It cannot
substitute for any row in `android-ntag215-checklist.md`.

Byte sequences used by the simulator are produced by `NfcPayload.encode`, i.e. the same codec the
reader uses.

## Release isolation — re-verified this sprint (real evidence)

Built `:app:assembleRelease` (R8 `isMinifyEnabled = true`, `isShrinkResources = true`), 3.2 MB.

Because the release is minified, class-name absence is weak evidence, so the check used unique
string literals instead:

| Marker | In release dex? |
|---|---|
| `"NFC simulator (debug only)"` (simulator title) | **absent** |
| `"Simulated tag"` | **absent** |
| `application/x-flint-nfc` (production MIME) | **present** |
| `"NFC tags"` screen path | present via `NfcTagsScreen` wiring in `MainActivity` |

Manifest (`aapt2 dump badging`):

- `uses-permission: android.permission.NFC` — present (normal, install-time, no runtime prompt)
- `uses-feature-not-required: android.hardware.nfc` — correct: Flint stays installable on devices
  without NFC
- **no NFC intent filters** and no exported NFC component: reader mode needs no exported surface,
  so the forged-intent surface stays at zero

## What would have to be true to call this "emulator validated"

A booted AVD with an NFC-capable image (not available here), a clean `flint-test` data set, and a
recorded run of: register → trigger → disabled → unknown token → duplicate tap → corrupt payload.
That run has not happened, and this document does not claim it has.
