# NFC Phase 1 — submission-readiness assessment

**Classification: `IMPLEMENTATION COMPLETE — VERIFICATION INCOMPLETE`**

**Independent acceptance gate: `ACCEPTED WITH DOCUMENTED LIMITATIONS`** — see
`independent-acceptance-review.md`. The gate found one **BLOCKER** (a `let`-array mutation that would
have stopped the entire iOS target from compiling) and one **MEDIUM** (a blank-tag write reported as
programmed without a read-back). Both were fixed during the gate; because there is no Swift compiler
here, the iOS fix is inspection-verified only.

Not `ANDROID VERIFIED — IOS VERIFICATION PENDING`, because Android's *physical* verification is
also pending. Not `BOTH PLATFORMS BUILD VERIFIED`, because iOS has never been compiled here.

| Platform | Implementation | Build | Automated tests | Physical device |
|---|---|---|---|---|
| Android | complete | **debug + release PASSED** | **117 NFC tests, 0 failures** | **NOT RUN** |
| iOS | source-complete | **NEVER COMPILED** | **NEVER RUN** | **NOT RUN** |

## 1. What can be asserted today, with evidence

- The Android feature **builds in both variants**. `:app:assembleDebug` and `:app:assembleRelease`
  both succeeded; the release APK is 3.2 MB, R8-minified.
- **117 core-NFC unit tests pass**, covering payload encode/decode, the rejection matrix, the CRC
  known answer, token generation, registration/duplicate handling, alias validation, target
  resolution (deleted/ambiguous/single), enable/disable, debounce, overlapping taps, cancellation
  propagation, the typed outcome set, reader lifecycle and reader-ownership arbitration, and the
  programming decision matrix.
- **Release isolation holds**: the debug simulator's unique strings are absent from the release dex,
  the production MIME is present, `android.hardware.nfc` is *not required*, `NFC` permission is
  present, and there are **no NFC intent filters** — no exported NFC surface.
- **Every fail-closed rule is implemented and tested**: unknown token, disabled tag, deleted target,
  ambiguous target, empty selection, malformed payload, engine exception, and a second tap inside
  the window. None of them start a session, and none are reported as success.
- **No irreversible tag operation exists** anywhere in the tree: no `makeReadOnly`, no
  `formatReadOnly`, no password write. A sticker carrying any data is refused, not overwritten.
- The NFC trigger **cannot bypass the session engine**: it calls `commitTimer` with the same
  `EditorSafety` and the same prerequisite gate the Timer uses.

## 2. What cannot be asserted

| Gap | Why | Consequence |
|---|---|---|
| iOS has never been compiled | no macOS/Xcode/Swift on this host | The Swift code is reviewed, not proven. Compile errors are likely; seven were already found and fixed by inspection alone. |
| Swift contract suite never executed | same | The Swift third of the payload contract is unproven, even though it ports the reviewed Java/Kotlin behaviour. |
| Apple entitlement absent and unrequested | Account Holder action | The scan code cannot run on a device until `com.apple.developer.nfc.readersession.formats` is granted. Nothing in the tree pretends otherwise. |
| No physical NFC validation | no NFC phone, no NTAG215 | The entire product promise — tap a sticker, start a routine — has never been executed. |
| No emulator NFC | the AVD image has no NFC service | Emulator evidence is synthetic and cannot substitute. |

## 3. What changed in this sprint

Three blocking or near-blocking gaps were found by auditing the tree, not from earlier reports:

1. **Nothing wrote a Flint payload.** Registration only read; a blank sticker could never become a
   Flint tag. Now `NfcProvisioning` decides and `NfcTagWriter` writes + verifies, non-destructively.
2. **Reader mode existed only on the NFC screen.** Tapping during normal use did nothing. Now a
   foreground reader is hosted app-wide, with a reference-counted arbiter for the screen hand-off.
3. **Reassignment bypassed the target gate**, and new registrations silently defaulted to the first
   focus. Both fixed.

Plus: an atomic in-flight reservation for concurrent taps, and a lint-caught static Activity leak.

The iOS work was completed source-only and then independently reviewed line by line, which found and
fixed seven defects including an unreachable scan screen, a non-failable initialiser delegating to a
failable one, and test fixtures that decoded hex text as UTF-8.

## 4. Known failures, classified

| Failure | Classification | Evidence |
|---|---|---|
| 3 `core-datastore` tests (AccessStateStore, OpenCreditStore, TimeLimitBootstrapMigration) | **KNOWN BASELINE** | Real-Preferences reopen tests; fail on this host's file locking; pre-existing at `491afca`; untouched by NFC |
| `AppDetailCopyTest > times show the weekday only when not today` | **KNOWN ENVIRONMENT** | Expects U+202F before AM/PM (JDK 21 CLDR); this host's JDK 17 emits a space; neither file is modified in this branch |
| `feature-nfc` lint `GradleDependency` | **INFORMATIONAL** | compileSdk 35 while 37 exists; house-wide, not NFC-specific |

## 5. The four blockers to submission

1. **Mac build + tests.** Run `nfc-contract/swift-conformance` (27 cases) first, then
   `make ios-gen && make ios-test`. Expect compile fixes; the code has never met a compiler.
2. **Entitlement.** Account Holder must confirm `com.apple.developer.nfc.readersession.formats`
   (`NDEF` suffices; `TAG` only adds the optional UID hint) and add it to `Flint.entitlements`.
3. **Physical Android validation.** `android-ntag215-checklist.md` (44 cases), with a real
   NTAG215. This is the only way to know the product works.
4. **Physical iOS validation**, after 1 and 2.

## 6. Deliberately deferred

- **D-07 metadata cleanup** stays unwired. No safe trigger exists across process death, and deleting
  mappings the active-session row still reads would be worse than leaving cosmetic rows behind.
- **D-07 history dual-name** is NOT APPLICABLE on Android (aggregate-only history).
- **TimerScreen dual naming** is recorded as a possible separate enhancement, not implemented.

## 6a. Accepted limitations carried into device validation

| ID | Limitation | Why it is accepted |
|---|---|---|
| F-02 | With the NFC management screen open but idle, neither reader owner is active, so a tap does nothing there. | Two owners sharing one per-Activity reader slot cannot both receive callbacks; mutual exclusion is what prevents a stale callback after a screen-owned scan. A passive mode on that screen would need its own exclusive read path and is not worth the risk now. |
| F-03 | iOS registry methods both throw and return an optional error. | No caller uses the return value. Normalising is a refactor, out of scope for a gate. |
| L-01 | **iOS does not program tags in Phase 1.** Stickers are written on Android only; iOS reads and registers them. | Scope decision for this phase — a Core NFC writer is not implemented. An iOS-only user needs an Android phone or a third-party NDEF writer to create a tag. |
| — | A tag discovered as `NdefFormatable` usually cannot be read back on the same `Tag` object. | Reported as "written, but it couldn't be confirmed" rather than success. Physical behaviour must be checked on a real sticker. |

## 7. Bottom line

The implementation is complete on both platforms and the Android feature is verified as far as an
NFC-less host allows: it builds, its logic is tested, and its release artefact is isolated. It is
**not submission-ready**, and it cannot become so on this machine: the product's core promise
requires a real sticker and a real phone, and half the contract requires an Apple toolchain.

None of the remaining work is design work. It is execution on hardware that this host does not have.
