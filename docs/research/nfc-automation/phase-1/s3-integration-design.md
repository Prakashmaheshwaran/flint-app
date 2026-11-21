# S3 — Android integration design (registered tag → app-group → existing session pathway)

**Status: DESIGN ONLY. Nothing implemented. No production file changed.**
Scope: resolve a scanned tag to exactly one saved app group and start an ordinary focus session
through Flint's existing editor-commitment authority.

---

## 1. Non-goals

- No new rules engine, no second session store, no direct rule writing.
- No stop / disable / downgrade action (start-only).
- No live-selection fallback.
- No UID usage of any kind (the tag token is the only key).
- No iOS work, no cross-platform validation, no background scanning.

---

## 2. End-to-end sequence

```
1  NfcAdapter reader callback (existing S1 screen)
2  NfcPayload.decode(record.payload)            → FlintTag(token) | NotFlint(reason)
3  TokenDebouncer.allow(token, nowMs)           → false ⇒ ignore (2 s window)
4  NfcTagStore.get(tokenHex)                    → registration | null ⇒ NoOpUnknown
5  registration.enabled?                        → false ⇒ NoOpDisabled
6  GroupsStore.groups (ready)                   → List<AppGroup>
7  matchTarget(groupIds, registration.targetId) → NONE | SINGLE | AMBIGUOUS
        NONE      ⇒ NoOpDeletedTarget
        AMBIGUOUS ⇒ NoOpAmbiguousTarget
8  group.apps + group.domains non-empty?        → empty ⇒ RefusedEmptyTarget
9  safety gate (mirrors TimerViewModel)         → unresolved ⇒ RefusedSafety
10 prerequisites gate                          → failure ⇒ RefusedPrerequisite(reason)
11 sessionRule(registration, group, now)        → BlockRule (session-…, enabled, schedule=null, future deadline)
12 commitments.commitTimer(rule, stamp, safety) → TimerStartResult.Applying | Rejected(reason)
13 Applying → UI "Started <alias>" ; Rejected → mapped refusal copy
```

Steps 2–11 are pure or store-read; **only step 12 mutates anything**, and it is an existing API.

---

## 3. Why step 12 is `commitTimer` and not `startSessionIfIdle`

`BlockRulesStore.startSessionIfIdle` is the atomic primitive, but calling it directly would bypass
the editor's authority (Harder-wait accounting, `EditorSafety`, rejection reasons). The manual Timer
already goes through the commitment layer:

```kotlin
// TimerViewModel.start() — the precedent S3 must mirror
val freshSafety = withContext(ioDispatcher) { safety() }
val stamp = protectionClock()
val unavailable = timerPrerequisiteFailure(protectionStatus.value, permissions, livePathA(), stamp)
    ?: if (!freshSafety.resolved) "Calling or Home safety could not be checked…" else null
if (unavailable != null) { … return }
val rule = timerRule(draft, timestamp, newId())
val result = commitments.commitTimer(rule, stamp, freshSafety)      // ← same call S3 makes
```

`commitTimer(rule, now: AccessClockStamp, safety: EditorSafety): TimerStartResult`
(`EditorCommitments.kt:108`) → `Applying` / `Rejected(reason)`.

**Consequence:** NFC inherits Harder waits, safety exclusions, and refusal semantics rather than
re-implementing them. If those gates refuse, S3 shows the same honest text the Timer shows.

---

## 4. Target resolution (D-20)

`GroupsStore.groups: Flow<List<AppGroup>>` (`GroupsStore.kt:20`) is the single source of truth for
saved selections. Resolution is a **count**, never a find-first:

```kotlin
val groupIds = groups.map { it.id }                    // full list, never a first-match lookup
when (matchTarget(groupIds, registration.targetId)) {
    TargetMatch.NONE      -> NoOpDeletedTarget
    TargetMatch.AMBIGUOUS -> NoOpAmbiguousTarget       // refuse; never pick [0]
    TargetMatch.SINGLE    -> groups.single { it.id == registration.targetId }
}
```

- The matcher is the already-tested contract function (`matchTarget`, AMB-01…14).
- **No fallback parameter exists.** There is no code path to `loadSelection()`-equivalent state
  (`FlintPreferences`/live selection) anywhere in the flow.
- The same gate runs at **registration** and **reassignment** (`checkRegistrationTarget`), so an
  ambiguous mapping cannot even be saved.

---

## 5. Session rule construction

Must satisfy `requireFiniteSession` (`BlockRulesStore.kt:75-78`): id prefixed `session-`, `enabled`,
`schedule == null`, future deadline.

```kotlin
internal fun sessionRule(
    name: String, group: AppGroup, minutes: Int, breakLevel: BreakLevel,
    nowEpochMs: Long, uniqueId: String,
): BlockRule {
    require(minutes in 1..1440)
    require(nowEpochMs <= Long.MAX_VALUE - minutes * 60_000L)
    require(uniqueId.isNotBlank())
    return BlockRule(
        id = BlockRule.SESSION_ID_PREFIX + "$nowEpochMs-$uniqueId",   // same shape as timerRule
        name = name,
        targets = BlockTargets(
            apps = group.apps,
            domains = group.domains,
            allowListMode = false,          // v1: no allow-list sessions from tags
        ),
        breakLevel = breakLevel,            // EASY | HARDER only
        expiresAtEpochMs = nowEpochMs + minutes * 60_000L,
    )
}
```

Deliberately identical in shape to `timerRule` (`TimerModels.kt:78`) so the engine sees an ordinary
timer session. `HARDCORE` is rejected at registration, not here, because it requires explicit
confirmation.

---

## 6. Invariants enforced

| Requirement | Mechanism |
| --- | --- |
| Exactly one target match | `matchTarget` count; `SINGLE` only |
| `NOOP_DELETED_TARGET` on zero | explicit branch, before any mutation |
| `NOOP_AMBIGUOUS_TARGET` on many | explicit branch; never `first()` |
| Start-only | the starter exposes **one** method; no `endTimerSession`, no `EditorChange(deleteIds)`, no `setEnabled` |
| No live-selection fallback | the starter takes `GroupsStore` only; no live-selection parameter exists |
| Existing authority preserved | all mutations go through `commitTimer` → `EditorCommitmentStore` → `BlockRulesStore`; the decision engine still arbitrates |
| No duplicate execution | two layers, §7 |
| UID not used | the starter takes a token string; no `Tag.getId()` anywhere |

---

## 7. Duplicate-execution prevention (two independent layers)

1. **Debounce (UI-level).** Per-token 2000 ms window, monotonic `SystemClock.elapsedRealtime()`.
   Handles physical bounce and repeated callbacks while a tag rests on the phone.
2. **Engine atomicity (correctness-level).** `startSessionIfIdle` refuses a second session while one
   is active (`BlockRulesStore.kt:46`); `commitTimer` surfaces that as `Rejected`. Survives process
   restart, rapid double-taps, and two different tags in quick succession.

Layer 1 is a UX guard; layer 2 is the guarantee. Neither alone is sufficient.

---

## 8. Failure mapping

| Outcome | User copy (draft) |
| --- | --- |
| `NoOpUnknown` | "This sticker isn't registered on this device." |
| `NoOpDisabled` | "This tag is turned off. Enable it in NFC tags." |
| `NoOpDeletedTarget` | "This tag points to a selection that no longer exists. Reassign or remove it." |
| `NoOpAmbiguousTarget` | "Two selections share an identifier, so this tag can't run safely. Delete the duplicate." |
| `RefusedEmptyTarget` | "This tag's selection has no apps." |
| `RefusedSafety` | "Couldn't check calling and Home safety. Try again." |
| `Rejected(reason)` | the Timer's existing `timerStartFailureText(reason)` |
| `Started` | "Started <alias>" + the normal ongoing-session UI |

No outcome is silent except an unregistered tag **during a scan** (which is also surfaced, so
"nothing happened" is never ambiguous).

---

## 9. Planned file surface (for implementation review, not created)

| File | Change |
| --- | --- |
| `core/core-nfc/src/main/kotlin/.../NfcSessionStarter.kt` | new — orchestration + rule factory (pure parts testable) |
| `core/core-nfc/build.gradle.kts` | add a test-only dependency for fakes; **no** dependency on core-datastore |
| `feature/feature-nfc/.../NfcScanScreen.kt` | call the starter after a `FlintTag`; render outcomes |
| `feature/feature-nfc/.../NfcDebouncer.kt` | new — per-token window |
| `core/core-datastore/.../NfcTagStore.kt` | new — `nfc_tags_v1` registry (D-17) |
| `core/core-datastore/.../DataStoreStores.kt` | register the store |
| `app/build.gradle.kts` / DI site | wire store + commitments into the NFC screen |

**Constraint:** keep `core-nfc` pure by defining an interface (`SessionStartPort`) that the feature
module implements with `EditorCommitmentStore`. That keeps every decision unit-testable on the JVM
without Android, exactly like S1.

---

## 10. Prerequisite from the S1 review

**F-1 must be fixed as part of S3.** Once a tap can start a session, a stale availability state
("NFC is on" after it was switched off, or the reverse) becomes a correctness and honesty problem,
not cosmetics. The fix is the lifecycle observer described in `s1-acceptance-review.md` §5.

---

## 11. Software-testable vs physical-device requirements

### 11.1 Software-testable (JVM/Robolectric — must be green before merge)

| # | Requirement | Test shape |
| --- | --- | --- |
| SW-1 | Single match resolves to that group | fake `GroupsStore` with one match |
| SW-2 | Zero matches → `NOOP_DELETED_TARGET`, **no** commitment call | fake recorder asserts zero interactions |
| SW-3 | Multiple matches → `NOOP_AMBIGUOUS_TARGET`, never `first()` | two groups with the same id; assert no start |
| SW-4 | Disabled registration → `NOOP_DISABLED` | |
| SW-5 | Unknown token → `NOOP_UNKNOWN` | |
| SW-6 | Empty group → refusal, no start | |
| SW-7 | Unresolved safety → refusal, no `commitTimer` call | |
| SW-8 | Session rule satisfies `requireFiniteSession` (prefix, enabled, `schedule == null`, future deadline) | direct assertion on the factory |
| SW-9 | Duplicate taps inside the window → one `commitTimer` call | debouncer + recorder |
| SW-10 | Two tags in quick succession → second is refused by `startSessionIfIdle` semantics | fake commitment returning `Rejected` |
| SW-11 | No live-selection fallback: the starter has no such dependency | compile-time signature test |
| SW-12 | Start-only: no stop/disable API on the starter | API surface assertion |
| SW-13 | Malformed/non-Flint payload never reaches the starter | scan-outcome test |
| SW-14 | Refusal reasons map to the documented copy | pure mapping test |
| SW-15 | `commitTimer` `Rejected` propagates the Timer's text | mapping test |

### 11.2 Physical-device requirements (cannot be automated here)

| # | Requirement | Why |
| --- | --- | --- |
| PH-1 | A real NTAG215 tap starts the mapped session | reader mode + NDEF delivery |
| PH-2 | The targeted apps actually block afterwards | decision engine + accessibility path |
| PH-3 | Harder wait is honoured for a Harder tag | real clock + engine |
| PH-4 | Session survives app backgrounding | monitor/service behaviour |
| PH-5 | Locked/backgrounded taps do nothing | AOSP `DISPATCH_FAIL` / reader-mode scope |
| PH-6 | `Disabled` state copy on a real device | emulator has no NFC to toggle |
| PH-7 | OEM variance (Samsung/Xiaomi/Oppo) | undocumented vendor behaviour |
| PH-8 | VoiceOver/TalkBack on the scan screen | accessibility pass |

---

## 12. Risks and rollback

| Risk | Mitigation |
| --- | --- |
| NFC bypasses safety gates | it must call `commitTimer`, never `startSessionIfIdle` directly; SW-7 asserts it |
| Wrong group resolution | count-based matching + SW-2/SW-3; no first-match anywhere |
| Duplicate sessions | debounce + engine atomicity (SW-9/SW-10) |
| Registry corruption blocks the feature | D-17 reject-whole-load with preserved bytes; feature degrades to "tags unavailable", never to an empty registry |
| Rollback | hide the Settings row and the `Detail.Nfc` branch; **no engine, schema or data change to revert** |

---

## 13. Open dependencies before implementation

| ID | Question |
| --- | --- |
| D-07 | does the tag alias become the session name? (design currently assumes yes) |
| D-15 | schema-2 record fields (`targetKind`, `durationMinutes`, `breakLevel`) — approved, not implemented |
| D-17 | `nfc_tags_v1` registry — approved, not implemented |
| F-1 | lifecycle/availability wiring must land with S3 |

**Nothing in this document has been implemented.**
