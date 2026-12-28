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
- **Everyday UX & accessibility repairs:** Improved VoiceOver labels, spoken durations in Insights, disabled action hints, Pomodoro stepper bounds, Dynamic Type reflow at large text sizes, narrow-screen layouts, and contrast across core and secondary sheets.

## In progress on this branch

These items are specified or in verification on `ios/continuous-improvement` and will move to **On this branch** once simulator and review checks pass:

- **Shortcuts status, repair, and counter refresh:** Read-only "Check Focus Status" Shortcut, one-tap monotonic "Re-apply rules" repair action, and immediate foreground refresh for break and open-credit counters.
- **Break-state hierarchy & iOS hardening checklist:** Visually separate **Resume block** from **End session** during Easy breaks, and add a collapsible, factual "Harden iOS Settings" checklist in Help (with the travel/auto-timezone caveat).
- **Recovery, concurrency, and durability hardening:** Follow-up removal-guard, open-credit clock, arming-health locking, and Shield extension fail-closed repairs.

## Next candidates under review

| Priority and need | Proposed change | Acceptance check |
| --- | --- | --- |
| 1. [Copy an existing schedule without rebuilding from scratch](https://github.com/foqos-community/foqos/issues/356) | Add **Duplicate** on a saved schedule to open an independent draft pre-filled with its apps, days, times, and strictness. | Explicit Save is required. Cancelling leaves existing rules untouched. Editing the copy never alters the original. |
| 2. [Take a planned holiday or day off without losing a recurring schedule](https://github.com/foqos-community/foqos/issues/694) | Allow skipping one upcoming occurrence of an idle recurring schedule, with automatic resumption on the next scheduled day. | Blocked while the schedule is active, routed through Voluntary Edit Delay when enabled, limited to one future occurrence, and never weakens active sessions or Pro cooldowns. |
| 3. [Confirm back-to-back schedule handovers leave no gap](https://github.com/foqos-community/foqos/issues/603) | Label adjacent handoffs in the 7-day preview and verify monotonic handoff when one schedule ends as the next begins. | An expiring schedule callback cannot clear the next schedule's shield. Adjacent windows stay visually distinct in the 7-day view. |
| 4. [See calm local focus consistency without punitive streaks or accounts](https://github.com/foqos-community/foqos/issues/268) and [export local break history](https://github.com/foqos-community/foqos/pull/664) | Show an "Active focus days (last 7 days)" count that credits multi-day sessions, plus an optional local CSV export of durations and break intervals only. | Multi-day sessions credit each covered calendar day. Export never includes Screen Time app tokens, app names, or network uploads. |

## Changes requiring more evidence or deferred

| Request | Decision and next test |
| --- | --- |
| [Time-zone shift guidance while travelling](https://discussions.apple.com/thread/250886171) | Deferred until higher-priority schedule features land. Verify that recurring schedules follow local phone time while active timed sessions and Emergency Pass cooldowns keep real elapsed duration. |
| [Share lists across devices](https://www.reddit.com/r/nosurf/comments/1nbiaba/app_blocker_recommendations/) | Deferred. Keep lists local and private. Do not export Screen Time tokens or require an account. |

## Evidence standard

Use [the branch verification record](../verification/ios-continuous.md) for simulator and unit-test state, and [the device acceptance plan](../acceptance/device-acceptance-plan.md) for signed physical-iPhone checks. Simulator passes never prove live Screen Time enforcement, Lock Screen redaction, or background delivery on hardware. A new finding takes priority over the next feature when it affects privacy, recovery, data integrity, protection, or basic usability.
