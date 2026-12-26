# v1 capability acceptance ledger

Evidence checkpoint: **2026-10-30**, merged `integration/v1` at
[`6f1170ba9442cfc04c766892bd8e83ae775d2616`](https://github.com/Prakashmaheshwaran/flint-app/tree/6f1170ba9442cfc04c766892bd8e83ae775d2616).
This is the coordinator-selected FINAL SHA after lanes B/C finished. The final delta
review includes #225–#231; no native/device run was performed by this docs lane.
This supersedes the initial `2b91849` implementation checkpoint; dated evidence below
retains its original source and does not become a run of this whole integration tree.
A later current-source re-check on **2026-11-15** against `main` at
[`7091924`](https://github.com/Prakashmaheshwaran/flint-app/tree/7091924) corrected stale
merged/open status statements only (#255–#274). That re-check produced no new capability,
device or hardware evidence, and no row was promoted to `DEVICE-VERIFIED`.
This is the current Flint implementation/acceptance index. The numbered capabilities come
from the [historical Opal inventory](../research/01-opal-feature-inventory.md); competitor
pricing and platform claims have not been re-researched. All protection tiers remain free.

## Reading a status

Each row is one capability on one platform. A status applies only to the **evidenced slice**
in that row; an outstanding gap is never a passing result. The PC column maps relevant
[ADR-012 §14](../architecture/protection-contract.md#14-acceptance-cases-and-release-evidence)
requirements, **not a certification that every mapped case passes**. Evidence keys below
link source/tests, merged PRs and dated runs. Old captures keep their original source/date.
No automated or simulator result establishes physical-device enforcement.

- `ABSENT`: the named behavior has no reachable implementation in the inspected release scope.
- `IMPLEMENTED-UNTESTED`: reachable source exists; no adequate capability-specific execution found.
- `UNIT-TESTED`: the cited logic/persistence/adapter tests pass; visible OS behavior is unproven.
- `CI-EMULATOR-VERIFIED`: the cited Android hosted E2E exercised the stated visible flow.
- `SIM-VERIFIED`: the cited iOS fixture presentation was observed; real authorization/shields are unproven.
- `DEVICE-PENDING`: an explicit hardware acceptance gate remains after the cited implementation checks.
- `DEVICE-VERIFIED`: physical hardware run with exact build/device/evidence; **no rows qualify**.
- `DEFERRED-BY-DESIGN`: explicitly outside this local v1 scope or an API exclusive to the other platform.

## Inventory capabilities

| ID / capability | Platform | Status | Evidenced slice and remaining boundary | Evidence | Relevant PC IDs |
| --- | --- | --- | --- | --- | --- |
| 1.1 Blocking sessions | iOS | UNIT-TESTED | Registration-before-shield, generation/tombstone authority, durable start replay, replacement/stop and bounded reboot checkpoints are tested. R-20 pre-migration absence with a retained session shield is now source-closed as unavailable (#251); #228 prevents stale break fallback overwriting a successor; real independent processes/shields are unverified. | [IS], [IR], [BFINAL], [REDTEAM] | PC-01–10, PC-61–66, PC-74–76 |
| 1.1 Blocking sessions | Android | CI-EMULATOR-VERIFIED | UI-authored rule survives process restart; real Accessibility shield and Easy release. Service is explicitly re-enabled by the test; no automatic recovery claim. | [AE], [AG] | PC-01, PC-22, PC-61, PC-65 |
| 1.2 Block Now / instant timer | iOS | UNIT-TESTED | Finite manual/Shortcut sessions use logical elapsed expiry and bounded reboot re-anchoring; early end callbacks cannot release early. Host-dead delivery/re-registration remains a device gate; no Pomodoro chain is inferred. | [IS], [IH], [BFINAL] | PC-01–10, PC-63–66, PC-74–76 |
| 1.2 Block Now / instant timer | Android | CI-EMULATOR-VERIFIED | Actual five-minute Timer completion/early end and restart persistence have hosted history evidence with blocking off. #173/#229 refuse arming without a live detector and distinguish Applying/Armed/Degraded, refresh refusal copy and label an unconfirmed saved plan. Mount-failure health remains open. | [AH], [CFINAL] | PC-01, PC-63–64, PC-67–68, PC-84 |
| 1.3 Date-specific one-shot future session | iOS | UNIT-TESTED | [#257](https://github.com/Prakashmaheshwaran/flint-app/pull/257): new-rule "One time" authoring (date + start/end in the saved zone, §9 DST endpoints, next-day end, past-start/15-min/24 h commit gate) registers one non-repeating DeviceActivity interval; trusted-clock start/end callbacks, then a visible Finished state that is never re-armed or repeated a week later. Pending/active edits keep ADR-012 rights. `FlintOneShotScheduleTests`; editor/card UI not driven, real Screen Time delivery unproven. | [#257](https://github.com/Prakashmaheshwaran/flint-app/pull/257), [IM], [REDTEAM] | PC-13–14, PC-54–56, PC-81 |
| 1.3 Date-specific one-shot future session | Android | UNIT-TESTED | [#257](https://github.com/Prakashmaheshwaran/flint-app/pull/257): dated `Schedule.date` authored as "One time" for new rules; editor store materializes it on the trusted timeline in the saved zone (shared DST/replay guard), a dated record is a 12th field that the pre-existing strict reader's `> 11` rule reports as a future (unavailable) store, a moved date is a weakening, Finished hides the switch and never repeats. `OneTimeEditorScheduleTest`, `ScheduleOccurrencesTest`, `DatedRuleCodecTest`; no emulator E2E or device run. | [#257](https://github.com/Prakashmaheshwaran/flint-app/pull/257), [AM] | PC-13–14, PC-54–58, PC-81 |
| 1.4 Recurring / Smart Schedules | iOS | UNIT-TESTED | Saved-zone registration/callback day checks, DST identity, gated revisions, frozen selections, trusted occurrence clocks and queued weakening are tested. R-07 anchorless/lost-anchor records with retained occurrence or queue evidence now re-anchor conservatively (source-closed by #251); native DST/overnight/capacity acceptance is unrun. | [IR], [IM], [BFINAL], [REDTEAM] | PC-02, PC-14, PC-54–58, PC-62, PC-73 |
| 1.4 Recurring / Smart Schedules | Android | UNIT-TESTED | Saved/anchored occurrence and DST/boundary reconciliation plus deferred editor changes are tested. Earlier stationary activation is local emulator evidence, not hosted schedule E2E; #225 adds trusted Time-Limit days; the wider migration/lifecycle drafts remain parked. | [AC], [CFINAL] | PC-14, PC-54–58, PC-61–62, PC-77 |
| 1.5 Arbitrary future start beyond 24 h | iOS | UNIT-TESTED | [#257](https://github.com/Prakashmaheshwaran/flint-app/pull/257): a one-time start any distance ahead (tested three days out) registers dated non-repeating components; a wall jump forward cannot start it early (carrier repaired) and the slot is released after its end. Far-future native delivery on hardware is unproven. | [#257](https://github.com/Prakashmaheshwaran/flint-app/pull/257), [IM] | PC-54–55, PC-81 |
| 1.5 Arbitrary future start beyond 24 h | Android | UNIT-TESTED | [#257](https://github.com/Prakashmaheshwaran/flint-app/pull/257): personal one-time dates at any distance (tested 30–53 days out) produce the exact next boundary for the existing publication/detector re-evaluation; same-boot wall jumps neither start it early nor end it early, and reboot after its end never replays. No emulator/device evidence. | [#257](https://github.com/Prakashmaheshwaran/flint-app/pull/257), [AM] | PC-54–58, PC-81 |
| 1.6 Block List | iOS | UNIT-TESTED | Opaque selection persistence/caps, immutable active targets and read-only App/Site detail are tested. Real picker/category membership and shields remain device gates. | [IR], [IM], [BFINAL], [UXFINAL] | PC-02, PC-48–50, PC-80 |
| 1.6 Block List | Android | CI-EMULATOR-VERIFIED | Hosted app pick/save/restart/shield flow; merged Apps and sites/detail uses the read-only per-target reader. Full catalog/category support and real picked-detail hardware acceptance are not established. | [AE], [AS], [CFINAL], [UXFINAL] | PC-01, PC-48–52, PC-80 |
| 1.7 Allow List | iOS | UNIT-TESTED | #218 refuses new/edited empty allow lists, including Sleep Full Assist without an allow group. Legacy saved empty lists keep running with a needs-attention note. Phone/default calling/in-call/SOS under .all(except:) is DEVICE-PENDING; move to option B if unsafe. #255 applies the same empty-list refusal and `.all(except:)` writer to immediate Allow List sessions. | [IM], [IR], [BFINAL], [DEVICE] | PC-24–26, PC-48–50, PC-52, PC-80 |
| 1.7 Allow List | Android | UNIT-TESTED | App-selection inversion, all-cause terminal floor and unresolved calling/Home-role handling are tested. #255 extends the same floor and refusals to immediate Allow List Timers. Domain allow-only is unsupported; actual default/custom dialer/Home/in-call remains device-pending. | [AS], [AM], [CFINAL] | PC-24–26, PC-48–52, PC-80 |
| 1.8 Website/domain blocking | iOS | UNIT-TESTED | #78 production per-cause Safari apply/clear, #197 established-key handling and #220 frozen child policies are merged/tested. Real Safari/token/category/overlap/pass cleanup and Private Browsing effects remain unverified on hardware. | [IW], [BFINAL], [UXFINAL] | PC-24–26, PC-32–33, PC-72 |
| 1.8 Website/domain blocking | Android | UNIT-TESTED | #153 source-pinned known-browser matrix, throttled same-tab reads and degraded/unconfirmed/unsupported health are tested. Path B is app-only; no observed complete browser/version/private-mode matrix. | [AW], [CFINAL], [UXFINAL] | PC-24–26, PC-32, PC-61, PC-77 |
| 1.9 Safari private-browsing/history restrictions | iOS | UNIT-TESTED | Cause-owned Safari filtering and immutable child policy are wired/tested; Private Browsing/history lock is an expected OS side effect requiring signed-device observation, not proven by the writer or CI. | [IW], [BFINAL], [DEVICE] | PC-41, PC-72, PC-77 |
| 1.9 Browser private-browsing/history restrictions | Android | ABSENT | URL inspection does not disable incognito or lock browser history. | [AW] | —; platform divergence |
| 1.10 Saved groups / routine presets | iOS | UNIT-TESTED | Saved groups/presets and frozen active selections are tested; editing a group does not authorize changing an active commitment. Social detox retains a 23:59–00:00 gap; no sync. | [IM], [BFINAL] | PC-13, PC-80 |
| 1.10 Saved groups / routine presets | Android | UNIT-TESTED | Five presets, named groups and transactional gated apply/delete are tested. General editor-domain archive/template migration remains parked; full current UI group flow is unobserved. | [AM], [CFINAL] | PC-13, PC-80 |
| 2.1 Time Limits | iOS | UNIT-TESTED | Threshold registration/observation, current-tier editor rights and trusted rule boundaries are tested. Real threshold delivery/reset remains unrun; R-07 anchorless occurrence/queue evidence is source-closed by #251; the R-28 remainder prevents whole-contract acceptance. | [IR], [IM], [BFINAL], [REDTEAM] | PC-15, PC-37, PC-54–58, PC-61–62 |
| 2.1 Time Limits | Android | CI-EMULATOR-VERIFIED | Hosted shield uses an already-exhausted zero budget. Both detectors use #225 saved-zone trusted days and durable max(OS, observed elapsed) floors, retaining consumption across clock/reboot/query loss. Positive-budget/device accuracy and parked lifecycle/migration work remain unverified. | [AE], [AC], [CFINAL], [REDTEAM] | PC-15, PC-37, PC-54–58, PC-61–62 |
| 2.2 Open Limits | iOS | DEVICE-PENDING | Coordinator R-12 bounded-grant decision: source-complete, runtime DEVICE-PENDING; #155 atomic up-to-300 s grants and #189 enabled acceptance. Separate first-use import defect R2p2-N03 is source-closed by #247; signed-device first use remains pending. Hard signed-device PC-28..38 gate: killed-host 300 s expiry, midnight, re-registration, lock contention; one-line revert plus fallback copy on failure. | [IO], [BFINAL], [DEVICE], [REDTEAM] | PC-16, PC-28–38, PC-59–60, PC-75–76 |
| 2.2 Open Limits | Android | UNIT-TESTED | #160/#175/#178 wire explicit up-to-300 s credits, minimum covering cap, durable per-target quota/import, trusted midnight clipping and both detectors; foreground entry does not charge. R2p2-N01 stale Time-Limit overlap race is source-closed by #247; physical expiry/midnight is unverified. | [AG], [AP], [CFINAL], [REDTEAM] | PC-16, PC-28–38, PC-59–60 |
| 2.3 Easy / Harder / Hardcore | iOS | UNIT-TESTED | Session/rule/limit/Sleep mutation authority, persisted Harder waits and scoped five-minute ordinary breaks are merged/tested. #228 fixes the stale session fallback; R-07 anchorless evidence is source-closed by #251. [#267](https://github.com/Prakashmaheshwaran/flint-app/pull/267) (merged 2026-11-15) projects acknowledged break history in fixture unit tests. Physical delivery remains open. | [IS], [IP], [BFINAL], [REDTEAM] | PC-04–27, PC-67–68, PC-79 |
| 2.3 Easy / Harder / Hardcore | Android | UNIT-TESTED | #139 durable editor/deferred rights and new/legacy Timer split are merged; #156/#175/#178 wire per-limit tiers, global pass and scoped breaks/credits. R-16 legacy Harder friction is source-closed by #247 at policy level; seeded migration-through-coordinator proof remains. | [AP], [AG], [CFINAL], [REDTEAM] | PC-04–27, PC-67–68, PC-79 |
| 2.4 Deep Focus / Hardcore commitment | iOS | UNIT-TESTED | Finite session/rule commitment, shared mutation authority and tier-gated exits are tested; ordinary weakening is denied/deferred. Open red-team variants and signed-device safety/expiry remain gates. #226 adds default-off captured consent and derived eligible finite-owner removal requests; corrupt/installing-owner retention and actual OS effects remain device-pending. | [IS], [IP], [BFINAL], [REDTEAM] | PC-04–16, PC-25–27, PC-68, PC-78–79 |
| 2.4 Deep Focus / Hardcore commitment | Android | CI-EMULATOR-VERIFIED | Hosted Hardcore shield/pass flow now reviews and confirms global recovery; #139 new Timer denies ordinary hold while grandfathered exits remain. This does not certify every editor, mount or OEM route. | [AE], [AP], [CFINAL] | PC-25, PC-41, PC-51, PC-67–68 |
| 2.5 Anti-bypass / clock / removal protections | iOS | UNIT-TESTED | Actual expiry callers use elapsed time and bounded reboot checkpoints; shared ledger/PIN/generation tests exist. R-20 retained-shield pre-migration and R-07 anchorless-evidence paths are source-closed by #251 (unverified on device); optional deletion guard runtime is separate. Revocation stays reachable; no reboot tamper-proof claim. | [IS], [IP], [PIN], [BFINAL], [REDTEAM] | PC-48–60, PC-69–71, PC-77–79 |
| 2.5 Anti-bypass / clock / removal protections | Android | UNIT-TESTED | Anchored rules, boot-bound grants, strict initialized accounting and lifecycle time confidence are tested. #225 closes the daily-reset source path with saved zones/retained usage; R2p2-N01 current Time evidence at credit commit is source-closed by #247. No Settings/uninstall/disable interception or cross-reboot tamper-proof guarantee. | [AS], [AC], [AG], [CFINAL], [REDTEAM] | PC-48–60, PC-69–71, PC-77 |
| 2.6 Emergency Pass | iOS | UNIT-TESTED | #161 commits rolling-seven-day use and global 60-minute recovery before release, ends transients and suspends/resumes rules; PIN-free minimal recovery is merged. R-04 open-ended targetless predecessor behind an unapplied replacement is now restored for ordinary stop/pass scope (source-closed by #251); hardware resumption/crash acceptance is unrun. | [IP], [IS], [BFINAL], [DEVICE], [REDTEAM] | PC-39–47, PC-59–60, PC-69, PC-83 |
| 2.6 Emergency Pass | Android | CI-EMULATOR-VERIFIED | #175 live global 60-minute recovery and rolling-use import, #205 bounded recovery handoff. Hosted Hardcore test performs review/review/confirm and observes release; complete 60-minute resumption/reboot/multi-window/OEM acceptance is unrun. | [AE], [AP], [AG], [CFINAL] | PC-39–47, PC-59–60, PC-69, PC-83 |
| 3.1 iOS Focus Filter | iOS | UNIT-TESTED | Owned finite Focus sessions share mutation authority, replay tokens and strict-tier errors; Easy Focus-off differs from strict finite stop. Real OS Focus delivery is unobserved. | [IS], [BFINAL] | PC-04, PC-07–09, PC-79 |
| 3.1 iOS Focus Filter | Android | DEFERRED-BY-DESIGN | Apple-only API; no Android system-focus equivalent promised. | [SCOPE], [AM] | PC-08–09 only for future equivalent |
| 3.2 Shortcuts / Siri / contextual automation | iOS | UNIT-TESTED | Start Session/Start Pomodoro/Stop Session share session authority and durable replay handling. Start Pomodoro starts the whole focus/rest chain when Rounds is 2–8 (rest defaults to the saved cadence; an out-of-bounds chain is refused); an empty Rounds keeps the legacy single focus round, so existing shortcuts are unchanged ([#259](https://github.com/Prakashmaheshwaran/flint-app/pull/259)). Siri discovery/background execution need hardware, and contextual triggers belong to Apple Shortcuts. | [IS], [IM], [BFINAL] | PC-03–10, PC-63–66 |
| 3.2 Shortcuts / contextual automation | Android | UNIT-TESTED | [#268](https://github.com/Prakashmaheshwaran/flint-app/pull/268): a Start focus Quick Settings tile and dynamic launcher shortcuts (Start focus plus up to 3 saved App Groups) open Today's Start focus sheet through a non-exported entry; a group pre-fills installed, non-floor apps only. Begin in Flint is the only commit, with the existing refusal copy; nothing starts, stops, pauses or shortens a session. The tile is active only for a fresh same-boot coordinator check naming an active cause, otherwise "Status unconfirmed"/degraded/inactive wording. JVM/Robolectric tests pass; the tile-click instrumented E2E is hosted-only and no emulator, launcher, PIN-gate (#256) or physical run is evidenced. No public automation intent, location or DND route; DEBUG seed receiver is test infrastructure. | [#268](https://github.com/Prakashmaheshwaran/flint-app/pull/268), [AM] | PC-03–10 for any future route |
| 3.3 Sleep / Morning Assist | iOS | SIM-VERIFIED | Dated Large/AX5 Sleep fixtures; #187/#224 preserve/show Rules tier, #218 refuses new empty Full Assist choices. Actual overnight/morning/pass and legacy safety acceptance remain unrun; audio is separate. | [SLEEP], [IR], [BFINAL] | PC-14, PC-27, PC-41–42, PC-54–58, PC-82–83 |
| 3.3 Sleep / Morning Assist | Android | UNIT-TESTED | #201/#207 preserve independent explicit night/morning tiers and first-enable semantics; #172 has dated large-text/compact emulator presentation. Overnight/boundary/OEM enforcement remains unrun. | [AM], [CFINAL], [UXFINAL] | PC-14, PC-41–42, PC-54–58, PC-82–83 |
| 3.4 Cross-device / desktop blocking | iOS | DEFERRED-BY-DESIGN | Local-only release; no rule sync, Mac client or browser extension. | [SCOPE] | —; out of personal v1 scope |
| 3.4 Cross-device / desktop blocking | Android | DEFERRED-BY-DESIGN | Debug local connected authoring is excluded from release and does not activate managed blocking. | [SCOPE], [AR] | —; out of personal v1 scope |
| 3.5 Android implementation / parity | iOS | DEFERRED-BY-DESIGN | Android aggregate is recorded on Android rows; no iOS parity claim inferred. | [SCOPE] | —; platform-specific aggregate |
| 3.5 Android implementation / parity | Android | DEVICE-PENDING | Native core, history and release-code hosted smoke exist; unresolved rows here and stock/OEM acceptance prevent full parity/release certification. | [AE], [AH], [AR], [DEVICE] | PC-01–84 as applicable |
| Gamification / streaks / rewards | iOS | UNIT-TESTED | #151/#202/#219 count confirmed outcomes/coverage conservatively; a start/deadline alone is Unconfirmed with zero completion/streak credit. No Gems/achievement catalog or rewards engine. | [IH], [FTRUTH] | PC-84 for history-derived streak only |
| Gamification / streaks / rewards | Android | UNIT-TESTED | Confirmed local history drives streaks; missing-terminal/uncertain-gap cases never invent completion/streak credit. No Gems/achievement catalog or rewards engine. | [AH], [FTRUTH] | PC-84 for history-derived streak only |

## Flint additions and explicit sub-capabilities

| ID / capability | Platform | Status | Evidenced slice and remaining boundary | Evidence | Relevant PC IDs |
| --- | --- | --- | --- | --- | --- |

| F01 Full repeated Pomodoro focus/rest chain | Android | UNIT-TESTED | One parent Timer carries a frozen plan (`PomodoroPlan` in core-model) persisted as a trailing optional rule field: phase is a pure function of trusted anchored elapsed time, the parent's own rule enforces only during focus, the phase boundary arms the existing evaluation timer, the tier governs the whole chain (Hardcore exit denied in focus and rest, rest is never an end), and the reconciler writes `planned` rest history with rest time excluded from focus totals. JVM/Robolectric only ([#261](https://github.com/Prakashmaheshwaran/flint-app/pull/261)): `PomodoroPlanTest`, `PomodoroProjectionTest`, `PomodoroCommitmentTest`, `PomodoroHistoryTest`, `PomodoroDraftTest`, `PomodoroSessionCardTest`, `GlobalRecoveryPolicyTest`; device enforcement, OEM detector timing and shield/glance pixels remain unverified. | [AM] | PC-27, PC-63–64, PC-84 |
| F02 Immediate Allow List session | iOS | UNIT-TESTED | #255 adds an Allow List mode to the Start focus session. Its app-only exceptions are frozen with the record, and every shield write (start, reconcile, monitor, crash recovery) dispatches on the recorded mode. Empty/category-only lists are refused before any write. Replacement treats a block/allow mode change as weakening per tier. Ordinary breaks are unavailable for it; Shortcuts/Focus stay block-list. The real `.all(except:)` shield and Phone/default calling/in-call/SOS remain device-pending. | [IM], [IS] | PC-01, PC-24–26, PC-48–50, PC-53 |
| F02 Immediate Allow List session | Android | UNIT-TESTED | #255 adds a Timer Allow List mode: an app-only inverted `BlockRule` with the same tiers, exit and history as a block-list Timer. Commit refuses an empty allow list and refuses a new one while calling/Home safety is unresolved. Engine tests show a Timer-shaped allow list never shields floor packages or runtime dialer/Home. No hosted E2E; a real shield and custom dialer/Home remain device-pending. | [AM] | PC-01, PC-48–50, PC-53 |
| F03 App-open PIN | iOS | SIM-VERIFIED | PIN create/relaunch/wrong-PIN/unlock/removal fixtures pass at default/AX5 in exact #223 UI run; #152 exposes minimal recovery without private content. No OS authority or physical VoiceOver proof. | [PIN], [UXFINAL], [BFINAL] | PC-50; recovery must remain reachable |
| F03 App-open PIN | Android | UNIT-TESTED | [#256](https://github.com/Prakashmaheshwaran/flint-app/pull/256): optional PIN, off by default. It is set, changed and removed from You › App lock; changing or removing needs the current PIN. It is stored as a PBKDF2-HMAC-SHA256 salted hash in app-private storage. Wrong attempts are throttled with a persisted wait from 30 s to a 1 h cap, timed on elapsed time and boot id. A cold-launch and resume gate hides MainActivity content from view, touch and TalkBack. The Recents thumbnail is hidden (API 33+), or the window is secured below API 33. App content is not composed while locked, so no dialog window can stay above the gate. The gate links to a **redacted** Emergency Pass/protection recovery (counts, no commitment names) and to App info, without the PIN. Recovery opened from a block screen still names commitments; that predates this PR and is an owner question. There is no in-app reset; clear storage or uninstall instead. JVM/Robolectric tests pass. A local `flint-test` emulator ran AppPinTest before the review fixes (the extended resume/redaction assertions are hosted-E2E only), and Recents/large-text were checked manually ([evidence](https://github.com/Prakashmaheshwaran/flint-app/tree/b3819092ae494ff676458ac9715444866ee9a7b4/docs/verification/android-pin-2026-11-11/README.md)). The hosted E2E, physical devices, TalkBack audio and the pre-33 FLAG_SECURE path are unverified. The live Recents tile of a just-left unlocked app is an OS limit. | [#256](https://github.com/Prakashmaheshwaran/flint-app/pull/256), [evidence](https://github.com/Prakashmaheshwaran/flint-app/tree/b3819092ae494ff676458ac9715444866ee9a7b4/docs/verification/android-pin-2026-11-11/README.md) | PC-50; recovery must remain reachable |
| F04 Safety-floor hardware acceptance | iOS | DEVICE-PENDING | #218 approved floor scope: reject new empty allow lists; retain legacy ones with attention. Signed-device Phone/default calling app/in-call/SOS under .all(except:) and opaque/all-category shields is a release gate; move to option B if shielding occurs. | [IR], [BFINAL], [DEVICE] | PC-48–52, PC-77 |
| F04 Safety-floor hardware acceptance | Android | DEVICE-PENDING | Terminal floor is tested before every cause, with #188/#215 unresolved-role/fresh-mount handling. Real default/custom dialer, Home, in-call and OEM permission surfaces remain unverified. | [AS], [CFINAL], [DEVICE] | PC-48–52, PC-77 |
| F05 Durable history / Today / Complete / Insights | iOS | SIM-VERIFIED | Dated seeded presentation remains fixture evidence. #151/#190/#202/#210/#219 test confirmed vs Unconfirmed, logical clear/end, stable replay IDs and conservative uncertain gaps. [#267](https://github.com/Prakashmaheshwaran/flint-app/pull/267) (merged 2026-11-15) projects typed ordinary-break start/end from the protection-ledger outbox in any process, with receipt-acknowledged stable IDs and host-refresh replay. It also replays a lost pass row, adding a terminal only with owner proof. These are fixture unit tests only; the row stays `SIM-VERIFIED` because no new device presentation was observed. Host-dead hardware history remains open. | [IH], [FTRUTH], [BFINAL] | PC-63–66, PC-70–71, PC-84 |
| F05 Durable history / Today / Complete / Insights | Android | CI-EMULATOR-VERIFIED | Real hosted Timer completion/early-end/restart evidence plus #165/#167 durable terminal/pass/break outbox projection and #217/#219 confidence/gap tests. #227 arbitrates new terminals per session and its raw hosted history has one outcome per session; old duplicate files stay readable. No complete operation-history/hardware claim. | [AH], [FTRUTH], [CFINAL] | PC-63–66, PC-70–71, PC-84 |
| F06 Optional focus-end notification | iOS | UNIT-TESTED | Preference/OS authorization and generic planned-end schedule/cancel tests. Host-dead cancellation and denied/late delivery remain device gates; delivery is not confirmed completion. | [IH], [FTRUTH], [DEVICE] | PC-63–64, PC-84 |
| F06 Optional focus-end notification | Android | UNIT-TESTED | Inexact alarm/journal recovery and distinct Focus end reminders channel are tested. Denied/channel-disabled/late/Doze delivery is unrun; reminder delivery is not completion evidence. | [AN], [DEVICE] | PC-63–64, PC-84 |
| F07 Read-only widgets / glance | iOS | UNIT-TESTED | #163 production commit publisher and #171 strict-validUntil reader/queue are merged/tested; shared shipping-view previews are labelled fixtures. No SpringBoard widget placement, host-dead freshness or physical delivery proof. | [IK], [GLANCE] | PC-61, PC-73, PC-84 |
| F07 Read-only widgets / glance | Android | CI-EMULATOR-VERIFIED | #169 wires live Hub/Path B leases and actual installed minified widget worker/unavailable/Open Flint test passes. Protected/history images use labelled fixtures; no hardware launcher/permission/reboot proof. #206 contextual health is tested. | [AK], [GLANCE] | PC-61, PC-73, PC-84 |
| F08 Live Activity / ongoing focus status | iOS | UNIT-TESTED | Default-off finite-armed ActivityKit plans, strict staleness, dismissal/opt-out races and runtime publish-to-read mapping are tested. Shared-view previews do not prove delivered Activity/Dynamic Island or lock-screen privacy. | [IK], [GLANCE] | PC-61, PC-73 |
| F08 Live Activity / ongoing focus status | Android | UNIT-TESTED | #169/#206 production publisher/service customization and contextual health are wired/tested. Optional Path A ID1002, mandatory Path B ID1001 and end reminders remain distinct; notification fixture pixels do not prove real policy/OEM delivery. | [AK], [GLANCE] | PC-61, PC-73, PC-77 |
| F09 Offline privacy policy / licenses screens | iOS | SIM-VERIFIED | You → Legal renders the bundled policy (byte copy of `docs/privacy-policy.md`) and notices (two OFL font families plus Flint's MIT license; no third-party libraries ship) as offline plain text, with no WebView or link opening. Parser/loader/packaged-policy unit tests; generator drift and built-bundle inventory checks gate `make verify-ios` and iOS CI (#260). Local fixture UI opened both documents at Large and AX5 on the iOS 27.0 iPhone 17 simulator (2026-11-11). VoiceOver on hardware and a published store-policy URL remain open. | [IL] | —; release transparency |
| F09 Offline privacy policy / licenses screens | Android | UNIT-TESTED | Native offline legal navigation, retry/back/restoration, generated release notices and packaged policy checks. | [AL] | —; release transparency |
| F10 Release packaging / store delivery | iOS | DEVICE-PENDING | Unsigned Debug/Release/privacy/fixture CI and #223 presentation are evidenced at their exact sources. Six signed bundles/profiles, five Family Controls approvals, hardware, archive/TestFlight and store delivery remain owner gates. | [ID], [IK], [UXFINAL], [STORE] | PC-48–84 where device required |
| F10 Release packaging / store delivery | Android | CI-EMULATOR-VERIFIED | Installed minified release-code rule/shield/break plus unavailable widget smoke pass at exact PR merge refs; APK/AAB/local-first checks are separate. Final owner signer/Play splits/update/hardware remain open; no old hash is a final-candidate attestation. | [AR], [GLANCE], [STORE] | PC-01, PC-22, PC-51; bounded release smoke |
| F11 Bundled sleep audio / stories / meditation | iOS | DEFERRED-BY-DESIGN | Content production excluded from local v1. Slow Uplift preference does not imply audio/reminders. | [SCOPE], [IM] | — |
| F11 Bundled sleep audio / stories / meditation | Android | DEFERRED-BY-DESIGN | No media delivery in local v1. | [SCOPE], [AM] | — |

## Evidence index

All PRs below are merged into this checkpoint unless explicitly described as outstanding.
Runs were read back through GitHub Actions; a run belongs to its linked PR head/merge tree,
not automatically to every later integration commit. Source links are repository-relative
for review against the checkpoint above. Test files establish scope; green suite totals are
not a substitute for a matching capability assertion.

- <a id="is"></a>**IS — iOS sessions:** [#91](https://github.com/Prakashmaheshwaran/flint-app/pull/91),
  [#130](https://github.com/Prakashmaheshwaran/flint-app/pull/130);
  [controller](../../ios-app/Packages/FlintCore/Sources/FlintCore/FlintSessionController.swift),
  [timing](../../ios-app/Packages/FlintCore/Sources/FlintCore/FlintSessionTiming.swift),
  [tests](../../ios-app/Tests/), [CI 40776064823](https://github.com/Prakashmaheshwaran/flint-app/actions/runs/40776064823).
- <a id="ip"></a>**IP — iOS policy/ledger:** [#112](https://github.com/Prakashmaheshwaran/flint-app/pull/112),
  [#120](https://github.com/Prakashmaheshwaran/flint-app/pull/120);
  [policy tests](../../ios-app/Tests/FlintProtectionPolicyTests.swift),
  [ledger tests](../../ios-app/Tests/FlintProtectionLedgerTests.swift),
  [CI 40769576347](https://github.com/Prakashmaheshwaran/flint-app/actions/runs/40769576347).
  Pure/transaction decisions do not prove all live callers.
- <a id="ir"></a>**IR — iOS recovery:** [#82](https://github.com/Prakashmaheshwaran/flint-app/pull/82),
  [#87](https://github.com/Prakashmaheshwaran/flint-app/pull/87);
  [reconciler tests](../../ios-app/Tests/FlintProtectionReconcilerTests.swift),
  [recovery safety tests](../../ios-app/Tests/FlintProtectionRecoverySafetyTests.swift),
  [CI 40780953866](https://github.com/Prakashmaheshwaran/flint-app/actions/runs/40780953866).
- <a id="im"></a>**IM — iOS existing model/entry scope:** [schedule model](../../ios-app/Packages/FlintCore/Sources/FlintCore/FlintScheduleRule.swift),
  [schedule controller](../../ios-app/Packages/FlintCore/Sources/FlintCore/FlintSchedulesController.swift),
  [Shortcuts runner](../../ios-app/Flint/Features/Shortcuts/FlintShortcutsRunner.swift),
  [Sleep controller](../../ios-app/Flint/Features/Sleep/SleepModeController.swift),
  [tests](../../ios-app/Tests/FlintRoutinePresetsTests.swift).
- <a id="iw"></a>**IW — iOS web:** [configuration/tests](../../ios-app/Tests/FlintWebRestrictionsTests.swift),
  [writer](../../ios-app/Packages/FlintCore/Sources/FlintCore/FlintWebRestrictions.swift).
  [#78](https://github.com/Prakashmaheshwaran/flint-app/pull/78),
  [#197](https://github.com/Prakashmaheshwaran/flint-app/pull/197) and
  [#220](https://github.com/Prakashmaheshwaran/flint-app/pull/220) are merged;
  see BFINAL for frozen policies and exact-source CI, not hardware Safari proof.
- <a id="io"></a>**IO — iOS Open Limits:** [current implementation](../../ios-app/Packages/FlintCore/Sources/FlintCore/FlintOpenLimit.swift),
  [accounting tests](../../ios-app/Tests/FlintOpenLimitsTests.swift), [ShieldAction](../../ios-app/Extensions/ShieldActionExtension/FlintShieldAction.swift).
- <a id="pin"></a>**PIN:** [dated simulator evidence](../verification/f2-ios-pin-lifecycle-2026-10-24/README.md),
  [validation evidence](../verification/f3-ios-pin-validation-2026-10-24/README.md),
  [#116](https://github.com/Prakashmaheshwaran/flint-app/pull/116).
- <a id="sleep"></a>**SLEEP:** [#110](https://github.com/Prakashmaheshwaran/flint-app/pull/110),
  [dated fixtures](../verification/h-ios-sleep-2026-10-28/README.md).
- <a id="ih"></a>**IH — iOS history:** [#90](https://github.com/Prakashmaheshwaran/flint-app/pull/90),
  [#117](https://github.com/Prakashmaheshwaran/flint-app/pull/117), [#132](https://github.com/Prakashmaheshwaran/flint-app/pull/132),
  [CI 40775660771](https://github.com/Prakashmaheshwaran/flint-app/actions/runs/40775660771),
  [fixture captures](../verification/f-ios-history-2026-10-28/README.md),
  [history contract](../architecture/focus-history.md), [source/tests](../../ios-app/Tests/FocusHistoryPresentationTests.swift).
- <a id="ae"></a>**AE — Android hosted E2E:** [#83](https://github.com/Prakashmaheshwaran/flint-app/pull/83),
  [suite/boundaries](https://github.com/Prakashmaheshwaran/flint-app/tree/b3819092ae494ff676458ac9715444866ee9a7b4/docs/verification/android-e2e.md),
  [green 5-case run 40779002986](https://github.com/Prakashmaheshwaran/flint-app/actions/runs/40779002986).
  The four shield/consent cases and real Timer history case have distinct fixtures and limits.
- <a id="as"></a>**AS — Android safety floor:** [#93](https://github.com/Prakashmaheshwaran/flint-app/pull/93),
  [#105 guard removal](https://github.com/Prakashmaheshwaran/flint-app/pull/105),
  [coordinator matrix](https://github.com/Prakashmaheshwaran/flint-app/tree/b3819092ae494ff676458ac9715444866ee9a7b4/android-app/blocking/blocking-overlay/src/testDebug/kotlin/com/flint/peakfocus/blocking/overlay/SafetyFloorCoordinatorMatrixTest.kt),
  [runtime floor](https://github.com/Prakashmaheshwaran/flint-app/tree/b3819092ae494ff676458ac9715444866ee9a7b4/android-app/blocking/blocking-overlay/src/main/kotlin/com/flint/peakfocus/blocking/overlay/SafetyFloorGate.kt),
  [CI 40753783076](https://github.com/Prakashmaheshwaran/flint-app/actions/runs/40753783076).
- <a id="ac"></a>**AC — Android continuous evaluation:** [#88](https://github.com/Prakashmaheshwaran/flint-app/pull/88),
  [CI 40776050830](https://github.com/Prakashmaheshwaran/flint-app/actions/runs/40776050830),
  [#146 local emulator evidence](https://github.com/Prakashmaheshwaran/flint-app/tree/b3819092ae494ff676458ac9715444866ee9a7b4/docs/verification/android-continuous-eval-2026-10-28/README.md).
  Path B budget had a +20.608 s first-visible upper bound; cold-start ANR under load is unresolved.
- <a id="ag"></a>**AG — Android durable grants:** [#84](https://github.com/Prakashmaheshwaran/flint-app/pull/84),
  [#136](https://github.com/Prakashmaheshwaran/flint-app/pull/136),
  [CI 40778888207](https://github.com/Prakashmaheshwaran/flint-app/actions/runs/40778888207),
  [live coordinator](https://github.com/Prakashmaheshwaran/flint-app/tree/b3819092ae494ff676458ac9715444866ee9a7b4/android-app/blocking/blocking-overlay/src/main/kotlin/com/flint/peakfocus/blocking/overlay/BlockScreenCoordinator.kt).
- <a id="ap"></a>**AP — Android pure policy:** [#118](https://github.com/Prakashmaheshwaran/flint-app/pull/118),
  [policy fixtures](https://github.com/Prakashmaheshwaran/flint-app/tree/b3819092ae494ff676458ac9715444866ee9a7b4/android-app/blocking/blocking-engine/src/test/kotlin/com/flint/peakfocus/blocking/engine/ProtectionPoliciesTest.kt),
  [CI 40768045817](https://github.com/Prakashmaheshwaran/flint-app/actions/runs/40768045817).
  This PR explicitly does not wire every live caller.
- <a id="am"></a>**AM — Android personal model/UI scope:** [model](https://github.com/Prakashmaheshwaran/flint-app/tree/b3819092ae494ff676458ac9715444866ee9a7b4/android-app/core/core-model/src/main/kotlin/com/flint/peakfocus/core/model/Models.kt),
  [draft](https://github.com/Prakashmaheshwaran/flint-app/tree/b3819092ae494ff676458ac9715444866ee9a7b4/android-app/feature/feature-blocklist/src/main/kotlin/com/flint/peakfocus/feature/blocklist/RuleDraft.kt),
  [Timer](https://github.com/Prakashmaheshwaran/flint-app/tree/b3819092ae494ff676458ac9715444866ee9a7b4/android-app/feature/feature-blocklist/src/main/kotlin/com/flint/peakfocus/feature/blocklist/TimerScreen.kt),
  [feature tests](https://github.com/Prakashmaheshwaran/flint-app/tree/b3819092ae494ff676458ac9715444866ee9a7b4/android-app/feature/feature-blocklist/src/test/kotlin/com/flint/peakfocus/feature/blocklist),
  [manifest](https://github.com/Prakashmaheshwaran/flint-app/tree/b3819092ae494ff676458ac9715444866ee9a7b4/android-app/app/src/main/AndroidManifest.xml).
- <a id="aw"></a>**AW — Android web scope:** [address adapters](https://github.com/Prakashmaheshwaran/flint-app/tree/b3819092ae494ff676458ac9715444866ee9a7b4/android-app/blocking/blocking-engine/src/main/kotlin/com/flint/peakfocus/blocking/engine/BrowserAddressBars.kt),
  [matching tests](https://github.com/Prakashmaheshwaran/flint-app/tree/b3819092ae494ff676458ac9715444866ee9a7b4/android-app/blocking/blocking-engine/src/test/kotlin/com/flint/peakfocus/blocking/engine/WebsiteMatchingTest.kt).
- <a id="ah"></a>**AH — Android history:** [#89](https://github.com/Prakashmaheshwaran/flint-app/pull/89),
  [#95](https://github.com/Prakashmaheshwaran/flint-app/pull/95), [#129](https://github.com/Prakashmaheshwaran/flint-app/pull/129),
  [#125 real Timer run](https://github.com/Prakashmaheshwaran/flint-app/pull/125),
  [retained E2E/source hashes](https://github.com/Prakashmaheshwaran/flint-app/tree/b3819092ae494ff676458ac9715444866ee9a7b4/docs/verification/f-android-history-2026-10-28/README.md),
  [aggregator/tests](https://github.com/Prakashmaheshwaran/flint-app/tree/b3819092ae494ff676458ac9715444866ee9a7b4/android-app/core/core-history/src/test/kotlin/com/flint/peakfocus/core/history/FocusHistoryContractTest.kt).
- <a id="an"></a>**AN — Android notification:** [#97](https://github.com/Prakashmaheshwaran/flint-app/pull/97),
  [history source](https://github.com/Prakashmaheshwaran/flint-app/tree/b3819092ae494ff676458ac9715444866ee9a7b4/android-app/core/core-history/src/main/kotlin/com/flint/peakfocus/core/history),
  [CI 40774519151](https://github.com/Prakashmaheshwaran/flint-app/actions/runs/40774519151).
- <a id="ik"></a>**IK — iOS glance/release:** [#127](https://github.com/Prakashmaheshwaran/flint-app/pull/127),
  [CI 40776986262](https://github.com/Prakashmaheshwaran/flint-app/actions/runs/40776986262),
  [glance tests](../../ios-app/Tests/FlintGlanceTests.swift),
  [privacy retention](../verification/ios-history-privacy-2026-10-28/release-retention.json).
- <a id="ak"></a>**AK — Android glance:** [#126](https://github.com/Prakashmaheshwaran/flint-app/pull/126),
  [CI 40778992856](https://github.com/Prakashmaheshwaran/flint-app/actions/runs/40778992856),
  [glance source/tests](https://github.com/Prakashmaheshwaran/flint-app/tree/b3819092ae494ff676458ac9715444866ee9a7b4/android-app/app/src/main/kotlin/com/flint/peakfocus/glance),
  [current status API #131](https://github.com/Prakashmaheshwaran/flint-app/pull/131).
- <a id="il"></a>**IL — iOS legal:** [#260](https://github.com/Prakashmaheshwaran/flint-app/pull/260),
  [legal screens](../../ios-app/Flint/Features/Settings/Legal/), [generator and inventory](../../ios-app/legal/),
  [tests](../../ios-app/Tests/FlintLegalDocumentTests.swift).
- <a id="al"></a>**AL — Android legal:** [#102](https://github.com/Prakashmaheshwaran/flint-app/pull/102),
  [legal implementation](https://github.com/Prakashmaheshwaran/flint-app/tree/b3819092ae494ff676458ac9715444866ee9a7b4/android-app/feature/feature-settings/src/main/kotlin/com/flint/peakfocus/feature/settings),
  [CI 40759739496](https://github.com/Prakashmaheshwaran/flint-app/actions/runs/40759739496).
- <a id="id"></a>**ID — iOS release:** merged [#71](https://github.com/Prakashmaheshwaran/flint-app/pull/71),
  [#74](https://github.com/Prakashmaheshwaran/flint-app/pull/74), [#77](https://github.com/Prakashmaheshwaran/flint-app/pull/77),
  [#85](https://github.com/Prakashmaheshwaran/flint-app/pull/85), [#134](https://github.com/Prakashmaheshwaran/flint-app/pull/134),
  [release gate](../store/ios/release-ci.md), [privacy inventory](../store/ios/privacy-api-inventory.md).
- <a id="ar"></a>**AR — Android release:** merged [#70](https://github.com/Prakashmaheshwaran/flint-app/pull/70),
  [#86](https://github.com/Prakashmaheshwaran/flint-app/pull/86), [#92](https://github.com/Prakashmaheshwaran/flint-app/pull/92),
  [#103](https://github.com/Prakashmaheshwaran/flint-app/pull/103),
  [installed release run 40768362729](https://github.com/Prakashmaheshwaran/flint-app/actions/runs/40768362729),
  [AAB/signing boundaries](https://github.com/Prakashmaheshwaran/flint-app/tree/b3819092ae494ff676458ac9715444866ee9a7b4/docs/store/android/README.md).
- <a id="scope"></a>**SCOPE:** [v1 build plan](../roadmap/v1-build-plan.md),
  [ADR-012](../architecture/protection-contract.md), [ADR-010/011 debug boundary](../architecture/00-architecture-decisions.md).
- <a id="device"></a>**DEVICE:** [consolidated runnable plan](device-acceptance-plan.md),
  [iOS detail](../verification/ios-device-acceptance.md),
  [Android detail](https://github.com/Prakashmaheshwaran/flint-app/tree/b3819092ae494ff676458ac9715444866ee9a7b4/docs/verification/android-device-acceptance.md).
- <a id="store"></a>**STORE:** [single human submission checklist](../store/README.md).

- <a id="bfinal"></a>**BFINAL — final iOS source integration:** merged
  [#162](https://github.com/Prakashmaheshwaran/flint-app/pull/162) editor authority,
  [#185](https://github.com/Prakashmaheshwaran/flint-app/pull/185) trusted rule clocks,
  [#196](https://github.com/Prakashmaheshwaran/flint-app/pull/196) generation/reboot/replay
  ([head 49df18f CI](https://github.com/Prakashmaheshwaran/flint-app/actions/runs/40992496167)),
  [#161](https://github.com/Prakashmaheshwaran/flint-app/pull/161) global recovery
  ([head 91399ba CI](https://github.com/Prakashmaheshwaran/flint-app/actions/runs/40979063744)),
  [#155](https://github.com/Prakashmaheshwaran/flint-app/pull/155) credit source
  ([head 0d82c20 CI](https://github.com/Prakashmaheshwaran/flint-app/actions/runs/40959163475)),
  [#189](https://github.com/Prakashmaheshwaran/flint-app/pull/189) enabled shield action,
  [#214](https://github.com/Prakashmaheshwaran/flint-app/pull/214)/[#221](https://github.com/Prakashmaheshwaran/flint-app/pull/221) scoped breaks
  ([head 684b80c CI](https://github.com/Prakashmaheshwaran/flint-app/actions/runs/41004111878)),
  [#218](https://github.com/Prakashmaheshwaran/flint-app/pull/218) empty-list floor,
  [#197](https://github.com/Prakashmaheshwaran/flint-app/pull/197)/[#220](https://github.com/Prakashmaheshwaran/flint-app/pull/220) Safari authority
  ([head 54a0f70 CI](https://github.com/Prakashmaheshwaran/flint-app/actions/runs/41006554580)),
  [#224](https://github.com/Prakashmaheshwaran/flint-app/pull/224) Sleep tier.
  Production authorities are [session](../../ios-app/Packages/FlintCore/Sources/FlintCore/FlintSessionController.swift),
  [rule arbiter](../../ios-app/Packages/FlintCore/Sources/FlintCore/FlintRuleArbiter.swift),
  [pass](../../ios-app/Packages/FlintCore/Sources/FlintCore/FlintEmergencyPass.swift),
  [credits](../../ios-app/Packages/FlintCore/Sources/FlintCore/FlintOpenCredit.swift),
  [breaks](../../ios-app/Packages/FlintCore/Sources/FlintCore/FlintOrdinaryBreaks.swift).
  Later [#228](https://github.com/Prakashmaheshwaran/flint-app/pull/228) fixes the stale session fallback
  ([head 29bc74e CI](https://github.com/Prakashmaheshwaran/flint-app/actions/runs/41011655763));
  [#226](https://github.com/Prakashmaheshwaran/flint-app/pull/226) wires the derived removal guard
  ([head 0031199 CI](https://github.com/Prakashmaheshwaran/flint-app/actions/runs/41012297569)),
  with [production reconciler](../../ios-app/Packages/FlintCore/Sources/FlintCore/FlintRemovalGuardReconciler.swift)
  and captured default-off preferences. Corrupt/installing owner inventory may retain the guard
  beyond its end until positively committed pass recovery (device row R08-08); legacy finite
  sessions lose the old guard at the first successful upgrade reconcile, without retroactive opt-in.
  Open variants below qualify every claim; injected adapters are not separate native processes.
- <a id="cfinal"></a>**CFINAL — final Android runtime:** merged
  [#139](https://github.com/Prakashmaheshwaran/flint-app/pull/139) editor rights,
  [#156](https://github.com/Prakashmaheshwaran/flint-app/pull/156) per-limit runtime tier,
  [#170](https://github.com/Prakashmaheshwaran/flint-app/pull/170) anchored rules,
  [#175](https://github.com/Prakashmaheshwaran/flint-app/pull/175)/[#205](https://github.com/Prakashmaheshwaran/flint-app/pull/205) global recovery,
  [#160](https://github.com/Prakashmaheshwaran/flint-app/pull/160)/[#178](https://github.com/Prakashmaheshwaran/flint-app/pull/178) credit ledger/runtime
  ([head 0866e77 unit/build](https://github.com/Prakashmaheshwaran/flint-app/actions/runs/40988381206),
  [hosted E2E](https://github.com/Prakashmaheshwaran/flint-app/actions/runs/40988381310)),
  [#192](https://github.com/Prakashmaheshwaran/flint-app/pull/192) missing-key integrity,
  [#173](https://github.com/Prakashmaheshwaran/flint-app/pull/173) Timer arm/refusal
  ([head 065dc9d CI](https://github.com/Prakashmaheshwaran/flint-app/actions/runs/41007079614)),
  [#188](https://github.com/Prakashmaheshwaran/flint-app/pull/188)/[#215](https://github.com/Prakashmaheshwaran/flint-app/pull/215) floor,
  [#193](https://github.com/Prakashmaheshwaran/flint-app/pull/193) Path B off-main startup,
  [#153](https://github.com/Prakashmaheshwaran/flint-app/pull/153) website matrix,
  [#201](https://github.com/Prakashmaheshwaran/flint-app/pull/201)/[#207](https://github.com/Prakashmaheshwaran/flint-app/pull/207) Sleep,
  [#213](https://github.com/Prakashmaheshwaran/flint-app/pull/213) mixed-tier end.
  [Actual coordinator](https://github.com/Prakashmaheshwaran/flint-app/tree/b3819092ae494ff676458ac9715444866ee9a7b4/android-app/blocking/blocking-overlay/src/main/kotlin/com/flint/peakfocus/blocking/overlay/BlockScreenCoordinator.kt),
  [transaction store](https://github.com/Prakashmaheshwaran/flint-app/tree/b3819092ae494ff676458ac9715444866ee9a7b4/android-app/core/core-datastore/src/main/kotlin/com/flint/peakfocus/core/datastore/ProtectionTransactionStore.kt),
  [Timer arm reducer](https://github.com/Prakashmaheshwaran/flint-app/tree/b3819092ae494ff676458ac9715444866ee9a7b4/android-app/feature/feature-blocklist/src/main/kotlin/com/flint/peakfocus/feature/blocklist/TimerArming.kt).
  Force-stop unbinds Accessibility: #173 refuses a new protected Timer without a live detector;
  test setup re-enabling the service does not establish force-stop survival.
  Final [#229](https://github.com/Prakashmaheshwaran/flint-app/pull/229) improves refusal presentation.
  [#225](https://github.com/Prakashmaheshwaran/flint-app/pull/225) head `bfd931c` closes R-18b's source path:
  [unit/build gate](https://github.com/Prakashmaheshwaran/flint-app/actions/runs/41012754941),
  [hosted E2E](https://github.com/Prakashmaheshwaran/flint-app/actions/runs/41012763752),
  [installed release](https://github.com/Prakashmaheshwaran/flint-app/actions/runs/41012763865).
  [Time usage store](https://github.com/Prakashmaheshwaran/flint-app/tree/b3819092ae494ff676458ac9715444866ee9a7b4/android-app/core/core-datastore/src/main/kotlin/com/flint/peakfocus/core/datastore/TimeLimitUsageStore.kt),
  [shared day accounting](https://github.com/Prakashmaheshwaran/flint-app/tree/b3819092ae494ff676458ac9715444866ee9a7b4/android-app/blocking/blocking-engine/src/main/kotlin/com/flint/peakfocus/blocking/engine/TimeLimitDayAccounting.kt)
  and both detector call sites retain the stricter canonical/legacy budget, saved zone and
  independent OS/elapsed high-waters. Foreground gaps over 30 s are not invented as usage;
  query/boot/clock uncertainty stays visible. The new `time-limit-measurement-unavailable`
  reason currently uses generic degraded UI/glance fallback; dedicated copy was not dispatched.
- <a id="ftruth"></a>**FTRUTH — confirmed history:** merged
  [#151](https://github.com/Prakashmaheshwaran/flint-app/pull/151),
  [#190](https://github.com/Prakashmaheshwaran/flint-app/pull/190),
  [#199](https://github.com/Prakashmaheshwaran/flint-app/pull/199),
  [#202](https://github.com/Prakashmaheshwaran/flint-app/pull/202),
  [#165](https://github.com/Prakashmaheshwaran/flint-app/pull/165)/[#167](https://github.com/Prakashmaheshwaran/flint-app/pull/167),
  [#210](https://github.com/Prakashmaheshwaran/flint-app/pull/210),
  [#217](https://github.com/Prakashmaheshwaran/flint-app/pull/217)/[#219](https://github.com/Prakashmaheshwaran/flint-app/pull/219).
  #219 head `6f5ffe8`: [iOS unit/unsigned gate](https://github.com/Prakashmaheshwaran/flint-app/actions/runs/41003684744),
  [Android variant/build gate](https://github.com/Prakashmaheshwaran/flint-app/actions/runs/41003684769),
  [12-case E2E](https://github.com/Prakashmaheshwaran/flint-app/actions/runs/41003684791).
  [Swift consumer](../../ios-app/Packages/FlintCore/Sources/FlintCore/FlintHistorySummary.swift),
  [Kotlin consumer](https://github.com/Prakashmaheshwaran/flint-app/tree/b3819092ae494ff676458ac9715444866ee9a7b4/android-app/core/core-history/src/main/kotlin/com/flint/peakfocus/core/history/FocusHistoryAggregator.kt).
  Missing terminals cannot become completed/streaks; uncertain gaps reduce a conservative bound.
  [#227](https://github.com/Prakashmaheshwaran/flint-app/pull/227), head `95ea865`, adds
  [terminal arbitration tests](https://github.com/Prakashmaheshwaran/flint-app/tree/b3819092ae494ff676458ac9715444866ee9a7b4/android-app/core/core-history/src/test/kotlin/com/flint/peakfocus/core/history/FocusHistoryTerminalArbitrationTest.kt)
  and whole-batch owner replay suppression; [hosted E2E](https://github.com/Prakashmaheshwaran/flint-app/actions/runs/41010388963)
  at merge-ref `945d039` has nine raw history captures, all parsed line-by-line with at most
  one terminal per session. The final five-row capture has one completion and one app-ui
  hold-to-end; legacy duplicates are not retroactively rewritten.
  Counts belong to distinct runs/Gradle variants and are not additive.
- <a id="glance"></a>**GLANCE — publishers and delivery boundaries:** merged
  [#163](https://github.com/Prakashmaheshwaran/flint-app/pull/163)/[#171](https://github.com/Prakashmaheshwaran/flint-app/pull/171)
  ([head f19e320 CI](https://github.com/Prakashmaheshwaran/flint-app/actions/runs/40797573355));
  [#157](https://github.com/Prakashmaheshwaran/flint-app/pull/157)/[#158](https://github.com/Prakashmaheshwaran/flint-app/pull/158)/[#169](https://github.com/Prakashmaheshwaran/flint-app/pull/169)
  ([final head ffaebff installed release smoke](https://github.com/Prakashmaheshwaran/flint-app/actions/runs/40972039921));
  [#184](https://github.com/Prakashmaheshwaran/flint-app/pull/184)/[#206](https://github.com/Prakashmaheshwaran/flint-app/pull/206)
  ([head bc4c992 CI](https://github.com/Prakashmaheshwaran/flint-app/actions/runs/40992674646)).
  [Actual installed widget test](https://github.com/Prakashmaheshwaran/flint-app/tree/b3819092ae494ff676458ac9715444866ee9a7b4/android-app/app/src/androidTest/kotlin/com/flint/peakfocus/e2e/GlanceStartupWidgetTest.kt)
  proves unavailable/Open Flint through a real AppWidgetHost; protected/history/notification
  fixture pixels and shared iOS view previews do not prove live enforcement or hardware delivery.
- <a id="uxfinal"></a>**UXFINAL — presentation:** merged
  [#145](https://github.com/Prakashmaheshwaran/flint-app/pull/145)/[#147](https://github.com/Prakashmaheshwaran/flint-app/pull/147)/[#189](https://github.com/Prakashmaheshwaran/flint-app/pull/189) iOS detail/shield;
  [#172](https://github.com/Prakashmaheshwaran/flint-app/pull/172)/[#179](https://github.com/Prakashmaheshwaran/flint-app/pull/179)/[#181](https://github.com/Prakashmaheshwaran/flint-app/pull/181)/[#203](https://github.com/Prakashmaheshwaran/flint-app/pull/203)/[#176](https://github.com/Prakashmaheshwaran/flint-app/pull/176) Android Sleep/Help/detail on [#177](https://github.com/Prakashmaheshwaran/flint-app/pull/177)'s reader.
  [#223 exact head 91fcbd2 UI](https://github.com/Prakashmaheshwaran/flint-app/actions/runs/41005146280):
  ten fixtures plus eleven Insights cases, including default/AX5 PIN. Earlier failed/superseded
  UI runs and dated screenshots remain historical; this is no Screen Time/VoiceOver result.
- <a id="redteam"></a>**REDTEAM — source review, not runtime certification:**
  [original audit](../verification/adr-012-redteam-2026-10-28.md) and
  [R2 pass 1 at 0f45cd2](../verification/adr-012-redteam-verification-2026-10-29.md) and
  [merged pass 2](../verification/adr-012-redteam-verification-pass2-2026-10-30.md) (#231).
  Pass 2 at `fb807ea` records 23 source-closed scopes, eight partial, zero reopened and
  three new findings (one P0/two P1), plus a separately pinned #224 R-27 source closure;
  it executed 49 targeted JVM history cases, not iOS/native/device gates. The older report
  counts stay frozen. #225/#226/#228 source closures below have independent implementation
  review and exact CI, but have not been re-verified by red-team after that pin.
  [#230](https://github.com/Prakashmaheshwaran/flint-app/pull/230) closes the later SystemBootTime
  declaration/verifier source gap in all six manifests; final signed-archive review remains open.

[IS]: #is
[IP]: #ip
[IR]: #ir
[IM]: #im
[IW]: #iw
[IO]: #io
[PIN]: #pin
[SLEEP]: #sleep
[IH]: #ih
[AE]: #ae
[AS]: #as
[AC]: #ac
[AG]: #ag
[AP]: #ap
[AM]: #am
[AW]: #aw
[AH]: #ah
[AN]: #an
[IK]: #ik
[AK]: #ak
[IL]: #il
[AL]: #al
[ID]: #id
[AR]: #ar
[SCOPE]: #scope
[DEVICE]: #device
[STORE]: #store
[BFINAL]: #bfinal
[CFINAL]: #cfinal
[FTRUTH]: #ftruth
[GLANCE]: #glance
[UXFINAL]: #uxfinal
[REDTEAM]: #redteam

## Status counts at this checkpoint

Counts reflect the current merged source at `main` `7091924` (re-checked 2026-11-15), not the
2026-10-30 integration SHA where this index began. 65 capability/platform rows
(the duplicate F01 Android `ABSENT` row was removed):
`ABSENT` **2**; `IMPLEMENTED-UNTESTED` **0**; `UNIT-TESTED` **39**; `CI-EMULATOR-VERIFIED` **9**;
`SIM-VERIFIED` **4**; `DEVICE-PENDING` **5**; `DEVICE-VERIFIED` **0**; `DEFERRED-BY-DESIGN` **6**.
Counts describe the bounded evidence above, not a percentage of product completion.
Earlier checkpoints listed 12 `ABSENT` / 31 `UNIT-TESTED` / 3 `SIM-VERIFIED`. Rows moved only
because their implementation merged (#255–#261, #274) or a duplicate row was removed; the
merged rows carry unit/fixture evidence, not device evidence.

## PC assertion evidence at its actual level

This is an assertion index, not a list of whole PC cases passed. The evidence index
above pins executed PR sources/runs; native adapter injection, Robolectric and pure
fixtures do not supply physical callback, corruption, inter-process or OS safety proof.

| PC requirements | Executed assertion slice / source | Level and remaining acceptance |
| --- | --- | --- |
| PC-01–10, 54–55, 58, 64–66, 74–76 | `FlintSessionControllerTests`, `FlintSessionAuthorityTests`, `FlintSessionCheckpointTests`, `FlintSessionAuthorityProjectionTests`: register-before-retire, exact generation/tombstone/replay, saved-remaining reboot bounds, no early callback release (#196/#182). | Native XCTest with injected clocks/adapters; R-20 pre-migration retained-shield fixture added; actual independent host/monitor/killed-host delivery remains open. |
| PC-10–21, 54–56, 60, 70–71 | `FlintRuleArbiterTests`, `FlintRuleReviewTests`, occurrence-clock/migration tests (#162/#185): exact revision, deferred queue, max Harder wait and strict domains. | Native unit/transaction tests; R-07 anchorless fixtures added; R-28 remainder plus real DST/monitor/zone acceptance remain. A synthetic future-one-shot fixture is not reachable date authoring. |
| PC-18–26, 59, 65, 72, 75 | `FlintOrdinaryBreakServiceTests`, `FlintOrdinaryBreakNativeTests`, `FlintBreakAuthorizationTests` (#214/#221): scoped 300 s grants, atomic waits, carrier failure/restore. | Injected native store/carrier tests; #228 current-session fallback guard is unit-tested; double-fault unreadable-context/current-session recovery, signed expiry and lock contention remain unverified. |
| PC-28–38, 59–60 | `FlintOpenCreditTests` and `FlintOpenCreditMigrationTests` (#155): three-credit/fourth-denied, concurrent last credit, final credit, no-charge category/other-cause denial, midnight clipping, missing initialized counter. | Native unit/ledger tests; enabled #189 requires signed-device killed-host 300 s expiry, midnight, re-registration and lock contention before release. |
| PC-39–47, 50, 69, 83 | iOS `FlintEmergencyPassScopeTests`, `SuspensionTests`, `ResumeTests`, `RuleClockTests` (#161/#185); Android `ProtectionTransactionStoreTest`, `GlobalRecoveryCoordinatorTest` (#175/#205). | Native/DataStore/Robolectric transaction and injected resume assertions; R-04 predecessor restoration fixture added; complete 60-minute/multi-window/reboot hardware recovery remain. |
| PC-10–21, 27, 52–55, 64, 67–68, 70–71 | Android `EditorCommitmentStoreTest` (#139/#173/#192), `TimerArmingTest` and refusal fixtures: DataStore gate, new/legacy Timer, anchored exits and no-detector refusal. | Executed JVM/transaction tests; mount-failure acknowledgement and physical stock/OEM controls remain. |
| PC-15, 25, 28–38, 47 | Android `DurableCoordinatorTest`, `OpenCreditStoreTest`, timed-credit policy/coordinator tests (#156/#178): saved tier, explicit debit, unavailable accounting and trusted reset. | JVM/Robolectric plus actual DataStore reopen; #225 adds real saved-zone/day/high-water/detector transaction tests; R2p2-N01 freshness race and positive-budget/device accuracy remain open. |
| PC-15, 54–60, 69–71 | #225 `TimeLimitDayAccountingTest`, `TimeLimitUsageStoreTest`, `TimeLimitEditorV3IntegrationTest`, `TrustedTimeLimitCoordinatorTest` and both detector handoff tests: max(OS, elapsed), saved-zone midnight, consumed floor across clock/boot/query loss, production capture and unrelated pass/Open availability. | JVM/DataStore/Robolectric at exact head bfd931c, full hosted gate green; actual upgraded install, UsageStats precision and stock/OEM timing remain unrun. |
| PC-46–53, 78 | #226 `FlintRemovalGuardIntegrationTests`: captured default-off consent, overlapping owners, positive recovery despite unreadable owners, pending off and derived-write/old-clear/marker ordering. | Native injected-writer/transaction tests at exact head 0031199; denyAppRemoval effects, revocation and corrupt/installing-owner end retention R08-08 require signed hardware. |
| PC-01, 22, 25, 41, 51, 61, 65, 84 (bounded flows) | `FlintSmokeTest` authored rule/shield, global recovery review/review/confirm, exhausted zero budget; `FocusHistoryTest`; final #219 E2E has twelve total cases including setup-policy tests. | Hosted API 36 emulator. Setup-only recovery (#166/#198/#208/#216) never retries app assertions; full pass duration, force-stop/OEM/browser/safety acceptance is not proved. |
| PC-61, 73, 84 | `FlintGlanceTests` #171 publish/blob/read and strict validity; Android publisher/health mapping #169/#206; actual `GlanceStartupWidgetTest` unavailable/Open Flint. | iOS unit/shared-view fixtures; Android JVM plus installed minified widget host. Real protected launcher/ActivityKit/notification/permission transitions remain hardware gates. |
| PC-50, 84 | #223 exact UI run: PIN create/relaunch/wrong/correct/removal at default/AX5, onboarding/schedule and Insights fixtures. | Hosted iOS simulator; no real Screen Time, report, full VoiceOver or device safety proof. |
| PC-63–66, 70–71, 84 | Mirrored #151/#202/#219 history tests: missing terminal is Unconfirmed, owner confidence, stable replay, clear/reopen, uncertain break/pass/rest/coverage worst-case cuts. | Native/real-store/JVM tests with bounded hosted Timer history. #227 raw-cardinality/explicit-plan arbitration is tested and observed in its hosted trace; no complete iOS break history or universal exactly-once/clock proof. |

## Open at v1 wind-down

These items were open when wind-down began; the table records their disposition at the
selected FINAL SHA, including the last merged fixes. Source closure never completes the
hardware campaign. B/C final reports, actual merged source/checks and the frozen R2 pass-2
report were reconciled; an open PR, lane claim or unrelated green test is insufficient.

| Item | Remaining path / acceptance | State |
| --- | --- | --- |
| R2p2-N02 (original P0, iOS) | Stale session-break fallback no longer writes over a successor/unverifiable owner; rule-owned stores still restore. | SOURCE-CLOSED by #228; [red-team re-verified 2026-11-11](../verification/redteam-reverify-2026-11-11.md) at `b888084`: the successor overwrite, production default seam, permanently due queue (bounded fail-closed re-shield) and clock/zone/reboot paths stay closed. **Double fault REOPENED**: with break context unavailable and the session projection absent or undecodable, the fallback wrote nothing and an expired break stayed released until the session ended. The fix (ledger-verified owner) is [#264](https://github.com/Prakashmaheshwaran/flint-app/pull/264), merged 2026-11-15; its DEVICE-PENDING acceptance below is unchanged. Real ManagedSettings/Shortcut paths are DEVICE-PENDING. |
| R2p2-N03 (P1, iOS) | Fresh-rule bootstrap can poison first Open-credit migration. | SOURCE-CLOSED by #247 for the fresh install; [red-team re-verified 2026-11-11](../verification/redteam-reverify-2026-11-11.md) at `b888084`: **REOPENED** for a v0.1.0 install that never used Open (the finding's second case) and for an interrupted fresh bootstrap, both of which still recorded the first quota unavailable until reset. The fix is [#262](https://github.com/Prakashmaheshwaran/flint-app/pull/262), merged 2026-11-15 and source-closed for both re-reported cases; the refill direction stays closed. #247's change: the rule-bootstrap receipt distinguishes a fresh install, so its empty Open-rule array is no longer read as established legacy evidence (`testBootstrapEmptyRulesFromFreshInstallDoNotMakeTheFirstOpenQuotaUnavailable`); a genuine legacy install without a receipt keeps the lost-counter refusal (`testSavedEmptyLegacyRuleArrayIsEstablishedNotAFreshInstall`). Signed-device first-use import remains DEVICE-PENDING (D08/D14). |
| R-07 (P0 residual, iOS) | Upgrade/occurrence without a trusted anchor still has a wall-time weakening path. | SOURCE-CLOSED by #251; [red-team re-verified 2026-11-11](../verification/redteam-reverify-2026-11-11.md) at `b888084`: 13 attack tests pass (absent, lost, undecodable or twice-lost anchor, backward wall, zone change, unusable durations, queue windows, process death, `time_uncertain`). A forged but well-formed anchor value is SUSPECTED and outside the fault model. A persisted ADR-012 record with a retained occurrence or queue but no anchor loads as an unavailable anchor, re-anchors once at the retained start (bounded by its saved duration) and records `time_uncertain`; a queue window is the fallback evidence. Residual: never-observed legacy imports (whose occurrence is itself wall-derived and carries legacy rights to that end) and rules with no retained occurrence/queue still start on wall time; native DST/monitor delivery is DEVICE-PENDING. |
| R-20 (P0 residual, iOS) | Pre-migration missing/unavailable session authority is not closed by post-generation fixtures. | SOURCE-CLOSED for the reported path by #251; [red-team re-verified 2026-11-11](../verification/redteam-reverify-2026-11-11.md) at `b888084` (retained-shield first upgrade and normal legacy idle pass; first-migration-during-break is unreachable because v0.1.0 had no ordinary breaks; post-migration loss during a break is the R2p2-N02 double fault, [#264](https://github.com/Prakashmaheshwaran/flint-app/pull/264)). Before any session generation (v2 ledger or pre-ledger install), an absent `flint.activeSession` with the session `flint` store still applied resolves unavailable; reconcile, old end callbacks and stop retain the shield. Residual: a lost record during an ordinary break (shield temporarily lifted) or for an open-ended session with no shield is still idle; the unavailable state has no dedicated reset flow (same as post-migration loss). Real ManagedSettings reads are DEVICE-PENDING. |
| R-04 (P1 residual, iOS) | Retained legacy predecessor can make Emergency Pass scope unavailable. | SOURCE-CLOSED by #251 for ordinary stop; [red-team re-verified 2026-11-11](../verification/redteam-reverify-2026-11-11.md) at `b888084`: **REOPENED** in the real crash state, where the replacement's snapshot and picker draft survive. Recovery re-applied the picker draft under the restored predecessor (releasing its own targets) and the Emergency Pass scope refused. The fix is [#263](https://github.com/Prakashmaheshwaran/flint-app/pull/263), merged 2026-11-15; its DEVICE-PENDING acceptance below is unchanged. #251's change: when the projection is the exact unapplied, expired replacement, installation recovery restores the generation's recorded unexpired targetless predecessor (retained resources, no target reapply), so ordinary stop and pass scope reach it. A missing or foreign projection still refuses. Hardware resumption/crash acceptance is DEVICE-PENDING. |
| R-16 (P1 residual, Android) | Imported Harder contributors skip preserved ordinary-break friction via legacyRights. | SOURCE-CLOSED by #247 at policy level; [red-team re-verified 2026-11-11](../verification/redteam-reverify-2026-11-11.md) at `b888084` through the real migration, transaction store and `GlobalRecoveryController`: the seeded count gives the preserved 900 s wait, and confirmation, resume and a second request keep 900 s. Legacy Time/Open, mixed contributors, process recreation and wall jumps pass. Legacy edit/stop rights no longer exempt a cause from the wait (`R16_importedLegacyHarderCauseStillPaysItsPreservedWait`). SUSPECTED (P2): a legacy budget-only Time cause is not seeded and starts at 60 s, bounded to the occurrence active at upgrade. |
| R2p2-N01 (P1, Android) | Credit acceptance can charge after a zero-minute Time Limit is added using stale measurement; the next evaluation still blocks, so this is a no-charge violation, not a demonstrated Hardcore access bypass. | SOURCE-CLOSED by #247 for zero-minute budgets; [red-team re-verified 2026-11-11](../verification/redteam-reverify-2026-11-11.md) at `b888084` (reducer and real controller, replay, added session, day boundary, unprovable measurement). **REOPENED** for positive budgets: evidence measured for a looser, stale definition still passed the readiness guard. The fix is [#265](https://github.com/Prakashmaheshwaran/flint-app/pull/265), merged 2026-11-15 and source-closed for positive budgets; `covers`/`retireInvalid` exposure is bounded by detector re-measurement. #247's change: credit and ordinary-break transactions derive Time contributors from the committed snapshot, so a committed zero-minute budget is exhausted on sight and the frozen click scope mismatches and refuses (`R2p2N01_timeLimitCommittedAfterTheClickStillBlocksInsteadOfGrantingABreak`). Physical expiry/midnight remains DEVICE-PENDING. |
| R-30 (P1 residual, Android) | Overlay mount failure is not reflected in health/Armed acknowledgement. | PARTIAL. No-live-detector refusal is merged (#173). Mount-failure feedback is SOURCE-CLOSED by #249 and [red-team re-verified 2026-11-11](../verification/redteam-reverify-2026-11-11.md) at `b888084` for its claimed scope: glance, Timer Armed, retries, fallback, safety floor and restart (15 of 16 attack tests). [#274](https://github.com/Prakashmaheshwaran/flint-app/pull/274) (merged 2026-11-15) then made Path B require a real overlay surface, rate-limited the Activity fallback per package, and kept suppressed retries from downgrading this health. The final display slice, the app-detail per-target projection reading "enforcing now" after a reported mount failure, is fixed in unmerged local work: `TargetRuntimeHealth` now returns the reported mount reason before any detector branch, so `enforcingNow` stays unknown for both rule and Time-limit causes (463 `blocking-overlay` unit tests green; the new tests fail against the previous source). That fix is unit-tested only, is not merged, and does not close the hardware row below. A throwing attach (Path A `addView` or the Path B overlay) or a missing overlay grant now goes to the existing fallback instead of crashing Main. A failed mount publishes `block-surface-mount-failed`; a mount that only requested the `BlockActivity` fallback publishes `block-surface-fallback-only`. Both reasons survive policy ticks on both coordinators, make the glance show degraded, and withhold Timer Armed until a primary surface attaches. Blocking, retries and start are unchanged. DEVICE-PENDING: a fallback launch dropped silently by background-activity-launch limits is not detected, so the reason stays fallback-only. Real `BadTokenException`/revocation timing is also unverified. The state lives in process memory only and a restart clears it. |
| R-24 / F01 (P1 original, iOS) | Interim one-round honesty is source-closed; the full repeated focus/rest parent is now merged source. | Display source is closed by [#259](https://github.com/Prakashmaheshwaran/flint-app/pull/259) (merged 2026-11-15), a single `FlintActiveSession` carrying a frozen `FlintPomodoroPlan` with pre-registered rest carriers and phase-from-trusted-elapsed projection. The table carries no separate F01/iOS capability row for it; this item is where its status is recorded, and its evidence is unit/fixture only. Real Screen Time carrier delivery, the finite DeviceActivity pool and hardware chain acceptance remain unrun, so do not reopen the fixed interim-copy finding and do not read this as device acceptance. |
| R-28 (P1, iOS) | Saved zone, dated/repeating registration, callback day checks and DST identity are source-closed; persisted one-shot terminal state, production one-shot creation/PC-81 and a rule-zone editor remain absent. | PARTIAL; no promotion of the closed source slice into whole-case/device acceptance. |
| R-18b daily Time Limits (original P0, Android) | Saved-zone trusted day/reset, durable max(OS, elapsed) used floor, editor-v3 capture/fault isolation. | SOURCE-CLOSED by #225 with independent reviews/CI; [red-team re-verified 2026-11-11](../verification/redteam-reverify-2026-11-11.md) at `b888084`: the trusted day, durable floor, zone, reboot, DST and handoff paths pass (24 tests), and the #250/#254 labelling and capture-retry tests pass. Physical/OEM measurement remains DEVICE-PENDING. #225 follow-ups: **state labelling** SOURCE-CLOSED by #250 (JVM tests only): a never-initialized or capture-pending usage store reads as retryable `IO`, matching its writers; orphaned Time keys and recorded capture failures keep their strict reason. **Capture-absent lastGood** SOURCE-CLOSED by `fix/android-r18b-capture-retry` (JVM tests only): a failed first-open zone/clock discovery is retried in the same process (before each write and on a markerless read, bounded backoff 1 s doubling to 60 s) through the same marker-only migration, which never re-captures, re-zones or rewrites legacy bytes; until it succeeds Time stays retryable `IO` with no ledger. A success then runs the normal editor preparation that initializes the ledger. On-device recovery timing is DEVICE-PENDING. A zero-minute budget is still not shielded before capture, because Time templates stay unreadable then. Left open, fail-closed by design: **warning lifetime** (history-unknown intentionally warns until trusted reset; clearing earlier needs OEM evidence that the OS channel is complete); **backward-reset QUERY_FAILED** (a logical day ahead of the wall cannot be queried without importing the prior raw day; elapsed floors keep enforcing). |
| R-08 iOS removal guard | Explicit default-off captured consent and one derived finite-owner writer, positive pass release and legacy-store migration. | SOURCE-CLOSED by #226; OS effects/revocation and R08-08 corrupt/installing-owner retention remain DEVICE-PENDING. |
| iOS required-reason API inventory | All six manifests and verifier now include SystemBootTime 35F9.1 for lock deadlines. | SOURCE-CLOSED by #230; final signed-archive re-inventory remains required. |
| PC-84 Android terminal arbitration | First explicit terminal wins; it replaces a provisional unknown end atomically and suppresses conflicting owner plan/terminal replay. | SOURCE/BOUNDED EMULATOR slice closed by #227; legacy duplicates remain readable, no whole-history exactly-once claim. |
| Android measurement copy | time-limit-measurement-unavailable now has a dedicated short note ("Time limits can't measure app use right now") and is contextual on the glance, like time-limits-need-usage-access; every other fault still degrades. | SOURCE-CLOSED by #248 (`TimeLimitMeasurementFallbackTest` PC-60); real-launcher widget/notification rendering remains DEVICE-PENDING. |
| Android Path B reliability (P1 scope) | #193 removes startup/query work from Main, but observed ANR root cause and first-mount wait remain unproved. | PARTIAL; no low-end/OEM reliability guarantee. |

**Coordinator release decisions:** R-12 is source-complete with Open acceptance enabled
by #189, runtime **DEVICE-PENDING**, a hard signed-device PC-28..38 gate. That coordinator
label covers the bounded-grant implementation; the separate first-use import defect
R2p2-N03 is source-closed by #247 but still needs signed-device first-use evidence before
whole-Open-capability closure. Revert
`FlintOpenCredit.shieldAcceptanceEnabled` in one line and restore fallback shield
copy if killed-host 300 s expiry, midnight, re-registration or lock contention fails.
R-26 uses option A: refuse new empty allow lists, retain saved empty ones with attention;
signed-device Phone/default calling app/in-call/SOS under `.all(except:)` remains
**DEVICE-PENDING**, moving to option B if safety fails. Android force-stop unbinds
Accessibility; #173 refuses Timer arming without a live detector.

## Remaining unevidenced capabilities and release boundary

The 2026-10-30 version of this section listed date-specific one-shots, arbitrary future
starts, the repeated Pomodoro chain, immediate Allow List Timers, Android automation,
browser private-mode lockdown, app PIN and offline iOS legal screens as absent. Current
`main` at `7091924` now has merged source for all of those except Android automation and
Android browser private-mode/history lockdown (rows `3.2` and `1.9`), each with unit or
fixture evidence and no device proof. They are unevidenced at the device level, not
unimplemented. Broader editor-domain migration and Android limit lifecycle work remain
parked drafts, not merged features:
[#180](https://github.com/Prakashmaheshwaran/flint-app/pull/180),
[#186](https://github.com/Prakashmaheshwaran/flint-app/pull/186),
[#222](https://github.com/Prakashmaheshwaran/flint-app/pull/222).

Neither platform has build/device-bound physical enforcement acceptance. Signed iOS
Screen Time, calling/category safety, killed-host callbacks, thresholds, Siri/Focus,
Safari/private-mode effects, pass/credit resumption and delivered widgets/ActivityKit
remain unrun. Android needs stock/OEM/API/browser/Doze/reboot, safety, positive-budget
measurement and real launcher/notification/permission-transition evidence. Generic reminders
do not prove completion. iOS owner lifecycle confidence call sites, typed acknowledged
ordinary-break history and complete operation history remain incomplete; consumer
plausibility cannot detect every internally consistent unmarked clock jump. No source-wide
exactly-once or complete time-confidence guarantee is made.

Six-bundle iOS signing/provisioning, Family Controls (Distribution) enablement on the five
Screen Time App IDs (entitlement granted to the account 2026-11-01), final
archive/privacy validation, owner-signed Android AAB/Play split/update evidence, genuine
media, public policy/support URLs and actual store declarations/upload/review/publication
remain human-owned. Live release readback found only v0.1.0's historical debug APK;
no integration-v1 release/tag/store availability is claimed.

Lane H's parked C01/C06/C12/C22/C23/C26–C28 documentation corrections are reflected in
the platform READMEs and this ledger. Dated research, red-team reports, UI captures and
historical changelog entries retain their original contents and source limits.
