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
- **Everyday UX, accessibility & durability hardening:** Follow-up removal-guard, open-credit clock, arming-health locking, and Shield extension fail-closed repairs, plus PIN setup VoiceOver save-error announcements, Sleep dial large-text reflow, disabled weekday dimming, and spoken timezone summaries.

## In progress on this branch

These items are specified or in verification on `ios/continuous-improvement` and will move to **On this branch** once simulator and review checks pass:

- **Calm 7-day focus consistency & local CSV export:** Show an "Active focus days (last 7 days)" summary and optional local-only 13-column CSV export of durations and breaks without app names or Screen Time tokens.
- **Planned one-time schedule skip:** Allow skipping one upcoming occurrence of an idle recurring schedule without disabling it, routing through Voluntary Edit Delay when enabled and automatically resuming on the next occurrence.

## Next candidates under review

| Priority and need | Proposed change | Acceptance check |
| --- | --- | --- |
| 1. [Take a planned holiday or day off without losing a recurring schedule](https://github.com/foqos-community/foqos/issues/694) | Allow skipping one upcoming occurrence of an idle recurring schedule, with automatic resumption on the next scheduled day. | Blocked while the schedule is active, routed through Voluntary Edit Delay when enabled, limited to one future occurrence, and never weakens active sessions or Pro cooldowns. |
| 2. [See calm local focus consistency without punitive streaks or accounts](https://github.com/foqos-community/foqos/issues/268) and [export local break history](https://github.com/foqos-community/foqos/pull/664) | Show an "Active focus days (last 7 days)" count that credits multi-day sessions, plus an optional local CSV export of durations and break intervals only. | Multi-day sessions credit each covered calendar day. Export never includes Screen Time app tokens, app names, or network uploads. |
| 3. [Time-zone shift guidance while travelling](https://discussions.apple.com/thread/250886171) and [time-zone predictability](https://apps.apple.com/us/app/opal-screen-time-control/id1497465230) | Show a calm in-app notice (no push notifications) when saved rules follow a different time zone from local phone time, with an opt-in review sheet to rebase idle rules only. | Never shifts active occurrences, active timed sessions, Pro cooldowns, or Emergency Pass; respects Voluntary Edit Delay; preserves daily-limit counters and uses zero Location permission. |
| 4. [Keep unattended Shortcut chains working after a backgrounded session ends](https://github.com/foqos-community/foqos/issues/645) | Reconcile a genuinely elapsed timed session before rejecting the next unattended Start Session / Start Pomodoro Shortcut. | Strictly fail-closed when remaining time > 0, clock/boot state is uncertain, or Emergency Pass recovery is active; preserves generic Lock Screen speech. |
| 5. [See how often Flint stepped in without per-app tracking](https://github.com/foqos-community/foqos/issues/574) | Show a local aggregate 7-day count of shield screens shown, with no app names, tokens, or Lock Screen exposure. | Non-blocking best-effort write never delays or weakens fail-closed shields; cleared with local history. |
| 6. [Add deliberate typing friction before ending a Harder session early](https://github.com/foqos-community/foqos/issues/529) | Offer an opt-in, paste-disabled typing check after a Harder session's normal wait completes. | Strictly additive on Harder only; never unlocks Hardcore, Pro cooldowns, or delays Emergency Pass; works with VoiceOver and Dictation. |

## Changes requiring more evidence or deferred

| Request | Decision and next test |
| --- | --- |
| [Add websites from the iOS Share Sheet](https://github.com/foqos-community/foqos/issues/605) | Deferred due to Apple `FamilyControls` `WebDomainToken` picker constraints; avoid splitting Safari URL rules from native Screen Time selections. |
| [Share lists across devices](https://www.reddit.com/r/nosurf/comments/1nbiaba/app_blocker_recommendations/) | Deferred. Keep lists local and private. Do not export Screen Time tokens or require an account. |

## Evidence standard

Use [the branch verification record](../verification/ios-continuous.md) for simulator and unit-test state, and [the device acceptance plan](../acceptance/device-acceptance-plan.md) for signed physical-iPhone checks. Simulator passes never prove live Screen Time enforcement, Lock Screen redaction, or background delivery on hardware. A new finding takes priority over the next feature when it affects privacy, recovery, data integrity, protection, or basic usability.
