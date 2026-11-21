# Phase 1 — Decision register (D-20 / D-21 approved)

**Legend:** ✅ approved · 🟡 conditional/partial · ⏸ deferred · ❓ awaiting your decision · ❌ rejected

---

## 1. Decisions D-01 … D-19

| ID | Decision | Status | Evidence / note |
| --- | --- | --- | --- |
| **D-01** | Isolate Phase 1 in a linked worktree | **✅ done** | `flint-nfc-phase1`, `feat/nfc-phase1-s2`, base `491afca`; original tree untouched |
| **D-02** | Foreground-only, start-only | **✅ approved** | `Decision` enum has no stop/disable/downgrade member |
| **D-03** | 19-byte identity-only payload | **🟡 prototype only — unfrozen** | Blocked on physical V-09 |
| **D-04** | Android module layout | **⏸ deferred** | No Android module created |
| **D-05** | Decoder + `case nfc` (O2) | **🟡 approved; implementation NOT authorised** | O2-01…O2-17 PASS (Java); production untouched; Swift T-1…T-20 pending |
| **D-06** | `originRoute` naming | **⏸ deferred** | Recommendation: keep `automation` |
| **D-07** | Alias as session name | **⏸ deferred** | Not implemented |
| **D-08** | Debounce 2000 ms | **✅ provisionally approved** | Java DEBB-01…09 + Kotlin DEBB-01…07 PASS |
| **D-09** | Rollout flag | **⏸ deferred** | No UI |
| **D-10** | Read-only tag locking | **⏸ deferred** | Nothing locks tags |
| **D-11** | Write NDEF on registration | **⏸ deferred** | No writing |
| **D-12** | iOS fallback if refused | **⏸ deferred** | Documented only |
| **D-13** | Apple entitlement | **🟡 investigation only** | **Request NOT submitted. Approval NOT received.** |
| **D-14** | Privacy owner | **❓ UNRESOLVED — owner not assigned** | Responsibilities/disclosures prepared; **no review performed or claimed** |
| **D-15** | Target = app-group id + schema 2 | **🟡 approved conditionally; identifier confirmed** | ID investigation complete: keep ids unchanged (32-bit iOS / 122-bit Android) |
| **D-16** | CRC byte | **🟡 conditionally approved** | `0xF4` KAT PASS; 152-bit + truncation PASS; Java + Kotlin agree; Swift **NOT RUN**; unfrozen |
| **D-17** | Storage keys + restore behaviour | **✅ approved** | `nfc_tags_v1` / `flint.nfc.tags`; reject-whole-load; preserve bytes; restore/deleted-group behaviour documented |
| **D-18** | Lossless `sourceWire` (O2) | **🟡 approved as part of O2; not implemented** | O2-01…O2-17 PASS (Java) |
| **D-19** | Alias = 1–64 Unicode scalars | **✅ approved** | Java + Kotlin, incl. 64-scalar/65-UTF-16 case |

---

## 2. Decisions arising from the ID investigation

| ID | Decision | Status | Detail |
| --- | --- | --- | --- |
| **D-20** | **Mandatory ambiguity guard** — exactly one match resolves; 0 → `NOOP_DELETED_TARGET`; >1 → `NOOP_AMBIGUOUS_TARGET`; checked at registration, reassignment and resolution; never first-match; never live fallback; explicit recovery path | **✅ APPROVED — recorded, not implemented** | Design: `d20-d21-ambiguity-and-id-allocation.md`. Tests: **AMB-01…AMB-14 PASS** in Java (194/194) and the shared subset in Kotlin (87/87) |
| **D-21** | **iOS collision retry** — keep the 8-char format; check candidates against all existing ids; retry on collision; never overwrite; injectable generator; no migration | **✅ APPROVED — recorded, not implemented** | Tests: **IDGEN-01…IDGEN-10 PASS** in Java; shared subset in Kotlin. Existing ids and registrations untouched |
| **D-22** | Migrate existing app-group ids to a stronger format | **❌ REJECTED** | No migration, no re-keying. Recorded as approved-rejected |

---

## 3. Cross-language parity

| Language | State | Result |
| --- | --- | --- |
| Java | **executed** | **194/194** (was 170; +14 AMB, +10 IDGEN) |
| Kotlin | **executed** | **87/87** (was 73; +14 D-20/D-21 cases) |
| Swift | **NOT RUN** | 27 XCTest methods prepared; **no Swift toolchain on this host**; D-20/D-21 Swift cases pending |

**2 of 3 languages proven. Three-language parity is NOT claimed.**

---

## 4. Outstanding approvals

| # | Request | Blocks |
| --- | --- | --- |
| **A-1** | **D-14** — assign the privacy owner | Release |
| **A-2** | **D-05/O2** — authorise the production change after Swift T-1…T-20 pass | Any `ios-app` edit |
| **A-3** | Run the Swift package on macOS (`RUN-ON-MAC.md`) | Closing D-16/D-19 parity and adding D-20/D-21 Swift tests |
| **A-4** | Confirm the three storage sub-questions in `d17-storage-and-restore-behavior.md` §8 | S3/S5 storage code |
| **A-5** | Authorise S1 / S3 / S5 when ready | Any production implementation |

---

## 5. Not started

S1, S3, S4, S5, S6, S7. No production code, manifest, Gradle, Xcode, entitlement, dependency, or
schema change. No commit, no push. Both working trees preserved.
