# Freeze and validation package — NFC Phase 1

**Implementation frozen.** The independent gate returned `ACCEPTED WITH DOCUMENTED LIMITATIONS`.
Nothing in this package claims submission readiness.

---

## 1. Frozen state

| Item | Value |
|---|---|
| Worktree | `C:\Users\diino\Desktop\Contributions\flint-nfc-phase1` |
| Branch | `feat/nfc-phase1-s2` |
| Base / HEAD | `491afca` (0 commits ahead) |
| Working tree | uncommitted + untracked by design — the feature lives here, not in a commit |
| Cross-platform code | 8 core-nfc sources · 12 NFC test files · 3 feature-nfc sources · 1 starter · 7 iOS files · 2 iOS edits |
| Primary checkout | `flint-app` @ `feat/streaks-experience` — **untouched** (49 / 9 / 16) |

**Change policy from here:** no new features, no refactors, no Android changes. A source change is
permitted only for (a) a genuine defect the Mac compiler proves, (b) a reproducible physical-test
defect, or (c) a concrete safety/security finding from review.

## 2. Package contents

### The nine acceptance reports

| Report | Covers |
|---|---|
| `sprint-audit-matrix.md` | The 30 requirements, status per platform |
| `android-implementation-report.md` | What was built this sprint, with executed evidence |
| `s4-ios-implementation-report.md` | iOS source-complete work + the 9 defects found by review |
| `cross-platform-protocol-parity.md` | Byte-level parity across Java/Kotlin/Swift |
| `android-emulator-validation.md` | Why emulator NFC is impossible; release isolation evidence |
| `physical-device-test-checklist.md` | Index for the two platform checklists |
| `ios-mac-handoff.md` | Exact Mac procedure, commands, expected results |
| `independent-acceptance-review.md` | The gate: findings, adjudication, decision |
| `submission-readiness-report.md` | Classification and blockers |

### The validation package added on freeze

| Document | Purpose |
|---|---|
| `ios-mac-handoff.md` | Source state (7 new + 2 modified, hashes), 27-test baseline, build/test commands, entitlement + provisioning checks, expected results |
| `android-ntag215-checklist.md` | 44 physical cases across programming, trigger, lifecycle, groups, corrupt storage, cross-device, accessibility |
| `ios-device-checklist.md` | 7 preconditions + scan/trigger/management/privacy/accessibility cases |
| `environment-findings.md` | The two pre-existing failures, isolated from NFC |
| `ios-mac-verification-report.md` | Output of the dedicated iOS Build & Test QA pass (environment gate) |

## 3. The three items the task asks to be recorded explicitly

### F-00 — Swift correction: FIXED, awaiting compiler verification

`FlintNfcRegistry.reassign` and `setEnabled` mutated a `let` array (Swift arrays are value types),
which would have stopped the iOS target from compiling. Both now use `var current`
(`ios-app/Packages/FlintCore/Sources/FlintCore/FlintNfcRegistration.swift`, `reassign` and
`setEnabled`).

**Status: fixed in source; not compiler-verified.** No Swift compiler exists on this host. The first
`xcodebuild` is the verification. If it still fails there, the diagnostic is the input — not a
rewrite.

### D-07 metadata cleanup — DEFERRED, deliberately unwired

Not implemented, and not to be implemented during validation. Reasons, unchanged:

- The only triggers available are ViewModel teardown and monitor/service exit; neither coincides
  reliably with "the session ended".
- Process death means an in-memory active-session set is unsafe — it would either leak mappings or
  delete mappings for a session that is still running.
- The side table is cosmetic. Leaving a stale row is a display annoyance; deleting a live row is a
  correctness bug.

A safe design needs a persisted active-session source plus a race-free check. That is a separate
investigation, not a freeze task.

### Physical testing and release deployment — PENDING

- **Physical NFC: not run.** No NFC phone, no NTAG215, no emulator NFC. Every row in both checklists
  is `NOT RUN`.
- **Release deployment: not attempted.** No store submission, no signing for distribution, no
  version bump.

## 4. Environment findings (separate, not NFC)

| ID | Failure | Classification |
|---|---|---|
| E-1 | 3 `core-datastore` tests (real DataStore reopen) | Known baseline — Windows file locking; fails at `491afca` with no NFC code |
| E-2 | `AppDetailCopyTest > times show the weekday…` | Known environment — JDK 17 CLDR emits a space where JDK 20+ emits U+202F; neither file modified here |

Full detail, reproduction commands and the "do not weaken the test" rule: `environment-findings.md`.

## 5. What is proven, and what is not

**Proven on this host (executed):**
- `:core:core-nfc:test` → **117 tests, 0 failures**
- `:app:assembleDebug` and `:app:assembleRelease` → passed
- `:feature:feature-nfc:lintRelease` → 0 errors, 1 house-wide warning
- Release APK: simulator strings absent, payload MIME present, NFC permission present,
  `android.hardware.nfc` not required, no NFC intent filters

**Not proven (and not claimed):**
- iOS compilation, unit tests, or runtime — **BLOCKED BY ENVIRONMENT** (no macOS/Xcode/Swift)
- Swift contract baseline (27 tests) — **BLOCKED BY ENVIRONMENT**
- Apple NFC entitlement — **REQUIRES ACCOUNT HOLDER**
- Any physical NFC behaviour, on either platform — **REQUIRES PHYSICAL DEVICE**
- Cross-platform tag exchange (Android-programmed tag read by iOS) — **REQUIRES PHYSICAL DEVICE**

## 5a. Scope fact — iOS does not program tags

Phase 1 writes stickers on **Android only**; iOS reads and registers them. An iOS-only user needs an
Android phone or a third-party NDEF writer to create a tag. This is a phase scope decision, not a
defect, and it is recorded in `ios-device-checklist.md` and in the readiness report as L-01.

## 6. Next stage, in order

1. **Mac:** `swift test` (27) -> `make ios-gen` -> `make ios-build` -> `make ios-test` (7).
   Fix only genuine compile defects; report each one.
2. **Account Holder:** grant `com.apple.developer.nfc.readersession.formats`, record the exact array,
   regenerate the profile.
3. **Android phone + NTAG215:** `android-ntag215-checklist.md`.
4. **iPhone + NTAG215:** `ios-device-checklist.md`, after 1 and 2.

Only after 1–4 may anyone reassess the classification. It is `IMPLEMENTATION COMPLETE —
VERIFICATION INCOMPLETE` today, and the honest path to a higher status is hardware, not prose.
