# What people want from an iPhone blocker

**Updated 28 December 2026.** People need to know which rule applies, when it ends, and what happens when rules overlap. They also want to tighten a session in progress, plan breaks without losing strictness, and trust that Lock Screen widgets stay private.

These notes come from public requests, reviews, and support cases. They identify everyday problems worth testing. They do not measure how common a problem is or prove how Flint behaves on a physical iPhone. The proposed solutions are Flint design decisions. No reviewer identities, app selections, or device records are collected.

## First protect the existing setup

| Need and public evidence | Branch work | How to check it |
| --- | --- | --- |
| [Repeat a usage allowance after each cooldown](https://www.reddit.com/r/nosurf/comments/1krh8he/) | Keep independent repeating counters. A rename preserves progress. A lost timer requires attention. | Run two complete cycles per rule and overlap two rules. Check the original deadline after repair. |
| [Keep independent groups separate](https://www.reddit.com/r/nosurf/comments/1fcoib9/) | Match the exact selection, rule, and timer generation. Keep a replacement timer intact during stale callbacks. | Change one group. Its previous callback cannot clear a newer rule or an unrelated shield. |
| [Make a scheduled block hard to stop](https://github.com/awaseem/foqos/issues/553) | Keep strict cooldowns without early stops or ordinary breaks. Retain the separate Emergency Pass. | Retry the Shortcut during grace and during the lock. Neither retry extends grace or ends the lock. |
| [Recover if an essential task is blocked](https://apps.apple.com/gb/app/screenzen-screen-time-control/id1541027222?platform=watch&see-all=reviews) | Keep Emergency Pass reachable during faults. Distinguish inaccessible records from an empty list. | Interrupt a read while editing and simulate a damaged timer. Verify draft recovery and an exact pass release. |
| [Keep custom durations free and simple](https://www.reddit.com/r/iosapps/comments/1xo4vci/looking_for_a_simple_free_or_onetime_payment_app/) | Retain free, local operation, with no account, telemetry, or new service. | Set a duration on a fresh install with no network connection. Check enforcement separately on a signed phone. |

## On this branch

The improvements below are implemented on `ios/continuous-improvement` and verified in simulator and unit tests (see [the verification record](../verification/ios-continuous.md)). Live Screen Time shielding, Live Activities, Lock Screen/StandBy redaction, Spotlight behavior, and notification delivery on hardware are tracked separately in [the device acceptance plan](../acceptance/device-acceptance-plan.md).

- **7-day schedule view:** In Rules, choose **Next 7 days** to see when schedules overlap, filter by overlapping days, and inspect overnight carryover in local phone time (including repeated hours on clock-change days).
- **Saved app groups:** Choose **Save as group** in Start focus, then tap **Use a saved group** inside any schedule, time limit, open limit, or cooldown. Replacing an existing selection requires confirmation, and each rule keeps an independent copy. Allow lists accept individual apps only.
- **Why is an app blocked?:** In Today, see which rules may apply and their separate end times. Missing data stays visible alongside readable rules, and Emergency Pass opens a review before any recovery action.
- **Schedule and limit pairing:** Open a saved block-list schedule or daily limit to see matching rules or start a separate draft with the same selection. Copies stay independent, and ending one rule never lifts the other.
- **Quick cooldown choices & custom number entry:** New cooldowns offer quick presets (5 minutes use / 25 minutes block, or 10 minutes / 15 minutes) plus direct numeric entry for cooldowns, daily minutes, and open counts.
- **Add-only mid-session tightening:** Add extra distracting apps or websites to an active focus session without removing existing targets, swapping categories, or shortening the deadline.
- **Monotonic session extension:** Extend an active focus session's duration without ever shortening a committed end time.
- **Easy session break budget:** Easy sessions support a planned multi-break budget with a 10-minute cooldown between breaks. Pro cooldowns and stricter modes keep their no-break policy.
- **Voluntary Edit Delay:** Opt into a deliberate waiting period before weakening or deleting rules between blocks, while keeping Emergency Pass recovery independent.
- **Opt-in heads-up notifications:** Optionally receive a local heads-up before a scheduled block starts or when an Easy break is about to end.
- **Lock Screen & StandBy privacy:** Live Activities and Lock Screen / StandBy widgets stay indistinguishable when locked and never expose blocked app details or recovery states.
- **Spotlight-safe Stop & Safari coupling clarity:** Remove the one-tap Spotlight Stop pill, require confirmation and post-confirmation App Lock checks for Easy Shortcut stops, keep Lock Screen Shortcut speech generic, and explain Apple's app-to-Safari domain coupling in Web & Safari and Help.
- **Shortcuts status, repair, and counter refresh:** Read-only "Check Focus Status" Shortcut, one-tap monotonic "Re-apply rules" repair action, and immediate foreground refresh for break and open-credit counters.
- **Break-state hierarchy & iOS hardening checklist:** Visually separate **Resume block now** from **End session** during Easy breaks, and add a collapsible, factual "Harden iOS Settings" checklist in Help (with the travel/auto-timezone caveat).
- **Duplicate saved schedule:** Tap **Duplicate** on any saved schedule to open an independent draft pre-filled with its apps, days, times, and strictness (explicit Save required; editing the copy never alters the original).
- **Back-to-back schedule handover clarity:** Adjacent schedules now display a calm **Back-to-back** seam marker and handover label in the 7-day preview (never shown when schedules overlap or are skipped), with unit-tested monotonic handoff across both callback orderings, midnight, DST, and Hardcore removal-guard continuity.
- **Calm 7-day focus consistency & local CSV export:** Stats now displays a calm **"Active focus days (last 7 days)"** summary (crediting multi-day sessions without streaks or accounts) plus an optional local-only 13-column CSV export of durations and break intervals with formula-injection neutralization, zero app names or Screen Time tokens, and automatic dismissal on App Lock or backgrounding.
- **Calm local "Times Flint stepped in" shield counter:** Stats now includes an always-visible local-only aggregate shield counter (Today / Last 7 days, rolling 90-day retention, 3-second repeat guard, honest `"—"` degraded fallback, cleared with local history, zero app names or tokens, and never exposed on Lock Screen or StandBy widgets).
- **Planned one-time schedule skip:** Skip one upcoming occurrence of an idle recurring schedule without disabling it (routing through Voluntary Edit Delay when enabled, keeping widgets and the 7-day schedule view accurate, automatically resuming on the following occurrence, and allowing immediate cancel with shield restoration).
- **Opt-in typing-challenge friction for Harder early stop:** Optional paste-disabled typing check strictly after a Harder session's normal countdown reaches zero, locked ON mid-session in Settings and preserved across Harder replacements, Shortcuts, and Focus Filter starts while keeping Hardcore, Pro cooldowns, Easy sessions, and Emergency Pass untouched.
- **Traveling time-zone shift guidance & idle-rule rebase:** Calm in-app notice and review sheet in Rules and the 7-day schedule view when saved rules follow an earlier time zone, letting you opt in to rebase idle recurring schedules (routing through Voluntary Edit Delay when enabled) while keeping active blocks, skipped occurrences, daily limits, Pro cooldowns, and Emergency Pass untouched, with zero Location or notification permissions.
- **Everyday UX, accessibility & durability hardening:** Follow-up removal-guard, open-credit clock, arming-health locking, and Shield extension fail-closed repairs, plus PIN setup VoiceOver save-error announcements, Sleep dial large-text reflow, disabled weekday dimming, and spoken timezone summaries.
- **Recovery, durability & unattended Shortcut chain hardening (Batch 3B):** Cross-domain post-reboot anchor checks (`R2`), Instagram removal-guard `pending` lifecycle (`R1`), `.recoverySuspended` sheet sync, and unattended Shortcut expiry-boundary hardening (`foqos#645`).
- **Opt-in personal reminder note on the blocked screen (`foqos#188`):** Optional 70-character personal reminder in You (App Group only) that replaces the default shield line when full cause and end time fit, staying isolated from Lock Screen widgets, Live Activities, Siri, Notifications, and CSV export.
- **Screen Time authorization clarity & full-app accessibility polish (Wave 6 #1 + Batch 3D/3E):** Plain-language guidance for all Screen Time authorization errors plus a collapsible Help troubleshooting checklist, WCAG Light-mode `FlintBrand.emberText` contrast for status pills and tab icons, and natural comma-separated VoiceOver copy across Emergency Pass, Limits, Sleep, Web Restrictions, Onboarding, and Stats.
- **Optional local daily focus target reference line (`foqos#373`):** Default-off local reference line (15m to 6h) over the 7-day Focus chart in Insights with zero streaks, badges, notifications, or enforcement changes.
- **Non-Gregorian calendar & early-warning break hardening (Batch 3C Part 1):** Explicit Gregorian `.calendar` tagging on carrier schedules (`D1`) and pre-lock `endSlack` wait on early Easy break callbacks (`D2`).
- **Overnight & DST end-time formatting (Batch 3C Part 2B) and Lock Screen / Siri privacy hardening (Batch 3F):** Calendar- and DST-aware weekday end-time formatting across host screens, widgets, Live Activities, Shortcuts, and queued rule cards, paired with locked-Siri authentication (`GetFocusStatusIntent`), broadened StandBy/Lock Screen widget redaction, 15-minute-aligned Focus Filter duration limits, and Focus Filter / widget VoiceOver polish.
- **Session DST auto-clear guards & Open Credit timing hardening (Batch 3C Part 2A):** Spring-forward 23h 59m wall-clock caps for regular sessions and Pomodoro chains, explicit Gregorian UTC auto-clear carriers across fall-back and timezone-switch clock changes, and lock-free pre-transition `endSlack` wait with injected-clock carrier planning for Open Credits.
- **Picker freeze guidance, allow-list essentials guardrail & UI polish (Wave 6 #3 + Polish Batch 3G):** Calm one-line Apple picker search-freeze tip outside all 7 Screen Time pickers (hidden on edit-locked cooldowns), non-blocking token-count-only 1–2 essentials reminder across all 3 Allow List surfaces, Light-mode `FlintBrand.emberText` status pill dot contrast, overnight/DST Home widget visual end-time formatting with `systemMedium` AX5 scaling, spoken Emergency Pass confirmation dialogs preserving PIN-route redaction, and natural spoken Daily Focus Target menu titles.
- **Non-Gregorian removal-guard & wall-clock anti-bypass hardening (Hardening Batch 4):** Explicit Gregorian schedule tags across all 6 system calendars for Usage Cooldown, Delayed Block, and Instagram one-shot schedules preserving App Deletion protection, same-boot monotonic wall-clock jump guards for Usage Cooldowns and Instagram Hardcore Night / daytime thresholds, immutable post-reboot midnight bridge realignment with jitter snapping and non-daily fail-closed bounds, and fail-closed corrupt-monotonic / edit-delay recovery-gate checks.

## In progress on this branch

These items are specified or in verification on `ios/continuous-improvement` and will move to **On this branch** once simulator and review checks pass:

- **Shortcuts Lock Screen/PIN, Emergency Pass recovery timing & immediate-Hardcore confirmation hardening (Hardening Batch 5):** Lock-Screen-safe local-auth guards for `StartSessionIntent`/`StartPomodoroIntent`, pre-lock `endSlack` wait on Emergency Pass recovery expiry, explicit confirmation before idle edits or travel rebases immediately activate a Hardcore schedule, pending-skip edit guards, atomic session re-arm rollback, and matured Harder replacement wait cleanup.

## Next candidates under review

| Priority and need | Proposed change | Acceptance check |
| --- | --- | --- |
| 1. [One-tap saved focus presets, Control Center & start-only NFC/QR quick-launch](https://www.reddit.com/r/shortcuts/comments/1w6y3xj/free_ios_app_blocking_that_reroutes_you_to_your/) and [Control Center launch](https://apps.apple.com/us/app/opal-screen-time-control/id1497465230) | Save up to 5 local focus presets in Start Focus plus a start-only iOS 18 Control Center button and NFC/QR Shortcuts recipe wired to `StartSessionIntent`. | Strictly start-only (monotonic); honors Hardcore confirmation, replacement, and recovery gates; generic Lock Screen label. |
| 2. [Multi-day "Time Off" pause for idle schedules](https://www.reddit.com/r/shortcuts/comments/1quzaic/automation_is_this_possible_set_screen_time_app/) and [flexible schedule exceptions](https://discussions.apple.com/thread/252234722) | Pause selected idle recurring schedules for 1–14 days with automatic resume and instant "Resume schedules now" recovery. | Idle schedules only; routes through Voluntary Edit Delay when enabled; never ends active blocks or Pro cooldowns; zero Calendar or Location permissions. |

## Changes requiring more evidence or deferred

| Request | Decision and next test |
| --- | --- |
| [Add websites from the iOS Share Sheet](https://github.com/foqos-community/foqos/issues/605) | Deferred due to Apple `FamilyControls` `WebDomainToken` picker constraints; avoid splitting Safari URL rules from native Screen Time selections. |
| [Share lists across devices](https://www.reddit.com/r/nosurf/comments/1nbiaba/app_blocker_recommendations/) | Deferred. Keep lists local and private. Do not export Screen Time tokens or require an account. |

## Evidence standard

Use [the branch verification record](../verification/ios-continuous.md) for simulator and unit-test state, and [the device acceptance plan](../acceptance/device-acceptance-plan.md) for signed physical-iPhone checks. Simulator passes never prove live Screen Time enforcement, Lock Screen redaction, or background delivery on hardware. A new finding takes priority over the next feature when it affects privacy, recovery, data integrity, protection, or basic usability.
