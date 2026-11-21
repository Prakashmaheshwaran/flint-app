# NFC Phase 1 — implementation audit matrix

Audited against the **current working tree**, not earlier reports. Worktree
`C:\Users\diino\Desktop\Contributions\flint-nfc-phase1`, branch `feat/nfc-phase1-s2`, base `491afca`.

Status vocabulary: `IMPLEMENTED AND VERIFIED` · `IMPLEMENTED BUT NOT VERIFIED` ·
`PARTIALLY IMPLEMENTED` · `NOT IMPLEMENTED` · `BLOCKED BY ENVIRONMENT` · `NOT APPLICABLE`.

"Verified" means a unit test in this tree exercised the behaviour and it passed **on this host**.
A behaviour that needs hardware or an Apple toolchain is never "verified" here, however good the
source looks.

| # | Requirement | Android status | iOS status | Evidence |
|---|---|---|---|---|
| 1 | Shared payload encoding | IMPLEMENTED AND VERIFIED | IMPLEMENTED BUT NOT VERIFIED | `NfcPayload.encode`; Java/Kotlin conformance tests; Swift conformance source exists but has never been compiled |
| 2 | Shared payload decoding | IMPLEMENTED AND VERIFIED | IMPLEMENTED BUT NOT VERIFIED | Rejection matrix tested in Kotlin; Java and Swift sources agree by inspection (Agent C) |
| 3 | Shared vectors | IMPLEMENTED AND VERIFIED | BLOCKED BY ENVIRONMENT | 4 vectors asserted byte-for-byte in Kotlin; Swift suite (27 cases) never run — no Swift toolchain |
| 4 | Random token generation | IMPLEMENTED AND VERIFIED | IMPLEMENTED BUT NOT VERIFIED | **New this sprint**: `NfcProvisioning.freshToken` (SecureRandom, 16 bytes, never all-zero); 3 tests |
| 5 | Token uniqueness and registration | IMPLEMENTED AND VERIFIED | IMPLEMENTED BUT NOT VERIFIED | `DUPLICATE_TOKEN` refusal tested in registry + coordinator |
| 6 | Tag registration | PARTIALLY IMPLEMENTED | PARTIALLY IMPLEMENTED | **New this sprint**: NDEF write path + read-back verification (`NfcTagWriter`). Decision logic unit-tested; the write itself needs a real tag |
| 7 | Tag alias editing | IMPLEMENTED BUT NOT VERIFIED | IMPLEMENTED BUT NOT VERIFIED | Alias validation unit-tested; the edit form has no UI test |
| 8 | Group selection | IMPLEMENTED AND VERIFIED | IMPLEMENTED BUT NOT VERIFIED | **Changed this sprint**: new registrations start with no selection; a missing/ambiguous target is refused before save |
| 9 | Group reassignment | IMPLEMENTED AND VERIFIED | IMPLEMENTED BUT NOT VERIFIED | **Changed this sprint**: row reassignment now goes through `NfcTargetResolver.checkRegistrationTarget` (previously unguarded) |
| 10 | Enable/disable | IMPLEMENTED AND VERIFIED | IMPLEMENTED BUT NOT VERIFIED | "a disabled registration never starts" |
| 11 | Remove registration | IMPLEMENTED AND VERIFIED | IMPLEMENTED BUT NOT VERIFIED | Registry `remove` tested |
| 12 | Scoped reset | IMPLEMENTED BUT NOT VERIFIED | IMPLEMENTED BUT NOT VERIFIED | `clear()` touches only `nfc_tags_v1`; no UI test proves the confirmation flow |
| 13 | Corrupt-storage handling | IMPLEMENTED AND VERIFIED | IMPLEMENTED BUT NOT VERIFIED | Codec throws whole-document; store never writes over corrupt data; UI shows failure |
| 14 | Unknown-token handling | IMPLEMENTED AND VERIFIED | IMPLEMENTED BUT NOT VERIFIED | Returns `NoOpUnknown`, never reaches the session port |
| 15 | Duplicate registration handling | IMPLEMENTED AND VERIFIED | IMPLEMENTED BUT NOT VERIFIED | Registry + coordinator tests |
| 16 | NFC unavailable/disabled behaviour | IMPLEMENTED AND VERIFIED | IMPLEMENTED BUT NOT VERIFIED | `NfcCapability` classification + lifecycle tests; real adapter states NOT RUN |
| 17 | Foreground reader lifecycle | IMPLEMENTED AND VERIFIED | IMPLEMENTED BUT NOT VERIFIED | **New this sprint**: `NfcReaderArbiter` (multi-owner, order-independent) + 11 tests; on-device NOT RUN |
| 18 | Background/locked-device behaviour | IMPLEMENTED BUT NOT VERIFIED | IMPLEMENTED BUT NOT VERIFIED | Reader mode is resumed-only by construction; no device run |
| 19 | Session trigger integration | IMPLEMENTED AND VERIFIED | IMPLEMENTED BUT NOT VERIFIED | **New this sprint**: app-wide foreground trigger routes through the one coordinator; ordering tests |
| 20 | Existing protection integration | IMPLEMENTED BUT NOT VERIFIED | IMPLEMENTED BUT NOT VERIFIED | NFC uses `commitTimer` with the same `EditorSafety` + prerequisite gate; the real engine was not exercised |
| 21 | Debounce behaviour | IMPLEMENTED AND VERIFIED | IMPLEMENTED BUT NOT VERIFIED | 2 s per-token window; tests |
| 22 | Duplicate and concurrent tap handling | IMPLEMENTED AND VERIFIED | IMPLEMENTED BUT NOT VERIFIED | **New this sprint**: in-flight reservation + a test that parks the first tap inside the engine |
| 23 | Process death/restart | IMPLEMENTED BUT NOT VERIFIED | IMPLEMENTED BUT NOT VERIFIED | Registry is durable DataStore; debounce is intentionally in-memory; NOT RUN |
| 24 | App-group rename/deletion | IMPLEMENTED AND VERIFIED | IMPLEMENTED BUT NOT VERIFIED | Deleted target refuses and **never** falls back; D-07 labels follow renames |
| 25 | Accessibility | PARTIALLY IMPLEMENTED | PARTIALLY IMPLEMENTED | Compose semantics exist on the management screen but were never audited with TalkBack |
| 26 | Privacy and user disclosure | IMPLEMENTED BUT NOT VERIFIED | IMPLEMENTED BUT NOT VERIFIED | No network/account in the NFC path (Agent C); store disclosure copy not reviewed |
| 27 | Android simulator isolation | IMPLEMENTED AND VERIFIED | NOT APPLICABLE | Simulator lives in `app/src/debug`; release scan reconfirmed this sprint |
| 28 | iOS entitlement and usage description | NOT APPLICABLE | BLOCKED BY ENVIRONMENT | Entitlement **absent and unverified**; usage string added in `project.yml`; no Apple toolchain to validate |
| 29 | Error handling and user-facing messages | IMPLEMENTED AND VERIFIED | IMPLEMENTED BUT NOT VERIFIED | Every typed outcome has copy; a test asserts none is blank |
| 30 | Android/iOS contract parity | IMPLEMENTED AND VERIFIED (payload) | BLOCKED BY ENVIRONMENT | Payload bytes agree across Java/Kotlin/Swift **by inspection**; Swift conformance never executed |

## What this matrix changes against the earlier reports

Three items were not in any prior report and were found by auditing the tree:

1. **#6 — nothing ever wrote a tag.** Registration only *read* an existing Flint payload, and no
   code anywhere created one. A blank NTAG215 could never become a Flint sticker, so the product
   flow in the brief could not be completed. Now implemented with a non-destructive writer.
2. **#17/#19 — the reader only existed on the NFC screen.** `enableReaderMode` was called solely by
   the management screen, so tapping a sticker during normal use did nothing. Now the app owns a
   foreground reader whenever the tabs are visible.
3. **#9 — reassignment bypassed validation.** The row-level "change selection" path wrote a new
   `targetId` with no target gate, unlike the save path. Now gated.

## Not applicable

- **D-07 history dual-name rendering** — Android history is aggregate-only (`FocusSessionsSection`
  renders totals/bars/streak, never a session row). Recorded as NOT APPLICABLE with evidence in
  `d07-dual-session-naming-implementation-report.md`.

## Deliberately still open

- **D-07 metadata cleanup** — unwired. A safe trigger does not exist (teardown vs monitor exit, and
  process death makes an in-memory active set unsafe). Not implemented to avoid deleting mappings
  the UI still needs.
- **Physical validation** — every row in `android-ntag215-checklist.md` and `ios-device-checklist.md`.
- **iOS build/test** — no macOS, Xcode, Swift or SwiftPM on this host.

## Verification totals for this sprint

| Suite | Tests | Failures | Classification |
|---|---|---|---|
| `:core:core-nfc:test` | **117** | 0 | PASSED |
| `:core:core-datastore:test` | 344 | 3 | KNOWN BASELINE FAILURE (DataStore file locks, pre-existing at `491afca`) |
| `:feature:feature-blocklist:test` | 269 | 1 | KNOWN ENVIRONMENT FAILURE (JDK 17 CLDR space vs U+202F; file unmodified in this branch) |
| `:app:assembleDebug` | — | — | PASSED |
| `:app:assembleRelease` | — | — | PASSED (R8, 3.2 MB) |
| `:feature:feature-nfc:lintRelease` | — | 0 errors, 1 warning | PASSED (`GradleDependency`) |
| Swift conformance (27 methods) | 0 run | — | BLOCKED BY ENVIRONMENT |
| `ios-app` unit tests | 0 run | — | BLOCKED BY ENVIRONMENT |
| Physical NFC (checklist A–F) | 0 run | — | NOT RUN |
