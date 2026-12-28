# What people want from an iPhone blocker

**Research date 28 December 2026.** People need to know which rule applies, when it ends and what will happen if another rule overlaps. They also want to set up a second rule without repeating the app picker.

These are individual requests, reviews and support cases. They identify problems worth testing. They do not measure how common a problem is or establish how Flint behaves on a device. The proposed solutions are Flint design decisions. No reviewer identities, app selections or device records are collected.

## First protect the existing setup

| Need and public evidence | Branch work | How to check it |
| --- | --- | --- |
| [Repeat a usage allowance after each cooldown](https://www.reddit.com/r/nosurf/comments/1krh8he/) | Keep independent repeating counters. A rename preserves progress. A lost timer requires attention. | Run two complete cycles per rule and overlap two rules. Check the original deadline after repair. |
| [Keep independent groups separate](https://www.reddit.com/r/nosurf/comments/1fcoib9/) | Match the exact selection, rule and timer generation. Keep a replacement timer intact during stale callbacks. | Change one group. Its previous callback cannot clear a newer rule or an unrelated shield. |
| [Make a scheduled block hard to stop](https://github.com/awaseem/foqos/issues/553) | Keep strict cooldowns without early stops or ordinary breaks. Retain the separate Emergency Pass. | Retry the Shortcut during grace and during the lock. Neither retry extends grace or ends the lock. |
| [Recover if an essential task is blocked](https://apps.apple.com/gb/app/screenzen-screen-time-control/id1541027222?platform=watch&see-all=reviews) | Keep Emergency Pass reachable during faults. Distinguish inaccessible records from an empty list. | Interrupt a read while editing and simulate a damaged timer. Verify draft recovery and an exact pass release. |
| [Keep custom durations free and simple](https://www.reddit.com/r/iosapps/comments/1xo4vci/looking_for_a_simple_free_or_onetime_payment_app/) | Retain free, local operation, with no account, telemetry or new service. | Set a duration on a fresh install with no network connection. Check enforcement separately on a signed phone. |

## Next improve everyday use

**On this branch** · In Rules, choose Next 7 days to see when schedules overlap. Filter by days with overlapping times. The preview includes overnight carryover and uses local time, including repeated hours on clock-change days. See [the verification record](../verification/ios-continuous.md).

Choose **Save as group** in Start focus. In a schedule, time limit, open limit or cooldown, tap **Use a saved group** and review the selection. Replacing an existing selection takes confirmation. The copy is independent, so later group changes cannot silently change the rule. Allow lists accept individual apps only. For a scheduled block and a separate daily cap, copy the same group into each and save each rule independently.

In Today, **Why is an app blocked?** lists rules that may apply and their separate end times. Missing data stays visible alongside the rules Flint can read. Emergency Pass opens a review before any recovery action.

Open a saved block-list schedule or daily limit to see matching rules. If no direct match exists, **Add a daily limit** or **Add a schedule** starts a separate draft with the same selection. Review it and choose Save. Cancel leaves both lists unchanged. The copy stays independent. A category can include apps that Flint cannot identify individually.

New cooldowns have **Quick choices** for 5 minutes of use followed by a 25-minute block, or 10 minutes followed by 15. Tap a number to enter a custom value. The same entry control works on daily minutes and open counts. Apply updates the draft. Save commits the rule.

| Priority and need | Proposed change | Acceptance check |
| --- | --- | --- |
| 1. [See how multiple daily schedules fit together](https://github.com/awaseem/foqos/issues/377) and [understand overlaps](https://github.com/foqos-community/foqos/issues/496) | Seven-day plan in the phone’s local time. Mark overlapping periods and each end time. | Weekdays, overnight tails, one-time sessions, travel and daylight saving agree with the rule clock. Adjacent windows stay distinct. A plan never claims a shield is active. |
| 2. [Avoid repeating the system picker](https://github.com/foqos-community/foqos/issues/496) | Copy a saved group into a rule draft. | Re-read before copying. Require review before replacement. Reject unsupported selections without changing the draft. A later group edit cannot change a saved rule. |
| 3. [Make editable time controls obvious](https://github.com/foqos-community/foqos/issues/496) and [set a custom cycle](https://www.reddit.com/r/nosurf/comments/1krh8he/) | Quick cooldown choices and direct value entry alongside the stepper. | No automatic save. Out-of-range entries and cancellation preserve the old value. Large text, narrow phones and VoiceOver retain usable controls. |
| 4. [Explain why an app is still blocked](https://appblock.app/help/apple/troubleshooting/) | Show the sources of a block and their end times. Distinguish a planned rule from verified protection. | Overlapping rules stay visible when one ends. An unavailable source must never be described as clear. |
| 5. [Combine scheduled blocks and daily caps](https://www.reddit.com/r/digitalminimalism/comments/1jd0nt2/) and [set caps for specific lists](https://github.com/foqos-community/foqos/discussions/483) | Explain how to use independent schedules and limits with the same selection. | Creating either rule cannot overwrite the other. The first expiry cannot lift the other restriction. |
| 6. [Make an essentials-only schedule](https://github.com/awaseem/foqos/issues/134) | Explain which groups are safe for the existing allow list. | A draft shows what stays available. Reject an empty list, unsupported categories and unavailable selections. |

## Changes requiring more evidence

| Request | Decision and next test |
| --- | --- |
| [Add distractions after starting a session](https://apps.apple.com/us/app/screenzen-screen-time-control/id1541027222?platform=mac) | Investigate add-only tightening. First prove the editor cannot remove a protected target, swap a category or shorten a frozen deadline. |
| [Limit editing between blocks](https://www.reddit.com/r/nosurf/comments/1h99s9k/) | Explore a voluntary edit window. Check travel, clock changes, missed windows and recovery before any lockout change. |
| [Several breaks per session](https://github.com/awaseem/foqos/issues/322) or [a period-wide break budget](https://github.com/foqos-community/foqos/issues/173) | Consider for Easy sessions only. Pro cooldowns keep their no-break policy. Test overlapping locks and repeat attempts first. |
| [Share lists across devices](https://www.reddit.com/r/nosurf/comments/1nbiaba/app_blocker_recommendations/) | Defer cross-device sync. Keep lists local and private. Do not export Screen Time tokens. |

## Evidence standard

Use the [branch verification notes](../verification/ios-continuous.md) for implementation state and the [device acceptance plan](../acceptance/device-acceptance-plan.md) for hardware checks. A new finding takes priority over the next feature when it affects privacy, recovery, data integrity, protection or basic usability.
