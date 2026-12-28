# iPhone development branch checks

This page covers work on the iOS development branch. The [capability ledger](../acceptance/v1-capability-ledger.md) remains the record for merged work. The [feedback backlog](../roadmap/ios-feedback.md) explains the order of improvements.

## Verified locally on 28 December 2026

The app and five extensions built in the unsigned iPhone 17 simulator environment. The combined run at `3b4b1cf` passed 2,012 simulator tests with zero failures (2,013 executed). One test required a signed App Group host with an active session and was skipped. The local iOS gate also passed 51 checks and verified all six privacy manifests.

| Area | What the tests exercise | Useful test suites |
| --- | --- | --- |
| Today and recovery | Overlapping rules, unreadable rules, direct Emergency Pass access, wrapping at the largest text size and out-of-order refreshes | FlintTodayBlockedStatusTests, FlintAccessibleControlTests, SettingsEmergencyPassPresentationTests |
| App removal | A damaged Instagram selection cannot trigger a new removal restriction. Valid schedules and cooldowns still qualify with consent. Temporary read failures preserve the previous decision. | FlintInstagramRemovalGuardTests |
| Instagram preset | Manual checks keep unconfirmed changes visible without retrying saves. A saved preset cannot reuse an old picker selection. Compact light and dark check rows fit at standard and maximum text sizes. | FlintInstagramPresetFeedbackTests, FlintInstagramEnableReservationTests |
| Daily allowance | Missing or stale usage events, late callbacks, trusted midnight, uncertain clocks, legacy backups, failed edits at rollover and peer limits through Emergency Pass | FlintActivityRegistrationTests, FlintRuleThresholdTests |
| Damaged timers | Healthy sibling expiry and resume, recovery with a shifted clock, retained wake-ups after a failed release, late writes after deletion and invalid preset retry dates | FlintDelayedBlockTests, InstagramCycleTests |
| Cooldown integrity | Unavailable storage versus an empty list, independent timers, selection identity, lost wake-up before or after a shield change and retry at the existing deadline | FlintUsageCooldownPolicyTests |
| Saved rules | Failure while editing, separate retry and creation paths, readable labels and room for large text | FlintRuleReviewTests, FlintUIComponentRegressionTests, FlintRuleLayoutTests |
| Schedules and daily limits | Matching saved selections, category uncertainty, changed rules, inaccessible records, allow-list exclusion and independent drafts | FlintRulePairingTests, FlintRulePairingCardTests |
| Group reuse | Review before replacement, revalidation of identity and contents, unsupported selections, an intervening lock, changed destination, unreadable storage and an independent copy | FlintRuleGroupTests, FlintRuleLayoutTests |
| Rule values | Both cooldown presets, custom pairs, local decimal digits, invalid pasted text and overflow, bounds, five-minute daily increments and saved-zone guidance when traveling | FlintRuleNumberTests, FlintRuleLayoutTests |
| Schedule timing | Saved time zones, device-local days, one-time expiry, overnight changes and independent countdowns for simultaneous rules | FlintScheduleDisplayTests, FlintScheduleWindowTests |
| Seven-day preview | Merged and adjacent intervals, overnight carryover, unknown zones, distinct repeated hours, invalid rules and pending edits. The plan stays separate from protection status. | FlintScheduleWeekTests, FlintRuleLayoutTests |
| Delayed block | A lost timer, failed clear, damaged durations, a newer owner, emergency recovery during a write and a retry that cannot extend the cycle | FlintDelayedBlockTests, FlintDelayedBlockShortcutTests, FlintRuleDeletionGuardTests |
| Privacy cover | A separate UIKit container keeps the opaque cover above the PIN content during resizing. Covered fields are excluded from input and accessibility. Duplicate lifecycle reports avoid extra redraws. | FlintAppLockTests, FlintPINTests |
| Widgets, Live Activity and shields | Pomodoro planned-rest state and stale bounds, backward-compatible ActivityKit Codable decode, Emergency Pass end-time preservation, hosted Glance widget and activity view layout, and strict-plus-Easy (including Pro cooldown) shield overlap wording; Lock Screen redaction hooks and Live Activity rendering remain physical-device-only | FlintGlanceTests, ShieldCopyTests |
| Instagram retry lifecycle | Scarce-capacity multi-pass retirement after failed commit or projection, foreign same-prefix monitor isolation, callback admission and window-rollover preservation of displaced retries | InstagramRetryLifecycleTests, InstagramCycleTests |
| Focus session anti-bypass | iOS 27 `boottime:` same-boot monotonic protection across wall-clock jumps and true-reboot fallback, Allow List Pomodoro mode preservation across rests and carrier repair, strict authority commitment checkpoints and denial of weakening Pomodoro replacements over continuous Hardcore blocks | FlintSessionAntiBypassTests, FlintBootIdentityVerdictTests, FlintSessionAuthorityProjectionTests |

Six delayed-block regression cases failed before their fixes. After the changes the focused suite and the full run passed. The earlier launch warnings about attaching a subview directly to a SwiftUI host and publishing lock changes during a view update were absent on the next focused and full runs.

## Repeating the checks

1. Inspect checkout ownership, current edits, the approved simulator and available disk space. Run the checks in [the contribution guide](../../AGENTS.md).
2. Use synthetic data in local tests. Inspect any failed or skipped cases, runtime UI warnings and the final result of a single complete run.
3. Review the small light and large dark component renders at normal and accessibility text sizes. Check visible labels, input sizes, contrast and what VoiceOver should read. Component renders do not establish that a live screen or a picker works.
4. Verify that only intended source, tests and documentation are staged. Keep raw logs, screenshots, signing data and selections private. Verify the pushed branch tip.

## Review still open

Eleven cooldown tests and three daily allowance tests reproduced failures before their respective repairs. All fourteen passed in the combined run. The tests cover failed releases, stale writes after deletion, lost authorization, Emergency Pass status and a failed queued edit after midnight. The Today headings fit in synthetic 375-point light and 402-point dark renders at the largest text size.

Five more delayed block tests reproduced failures before their respective fixes. All 85 tests in FlintDelayedBlockTests passed. The new cases cover concurrent starts, failed writes, damaged records and Emergency Pass activation during monitor confirmation.

Three Instagram timer tests failed before the retry adjustment and passed after it. They cover invalid dates, old or future dates and the 23-hour and 25-hour days around daylight saving changes. Valid backup times and usage monitors stayed unchanged.

The Emergency Pass card now starts 460 points down in both large-text samples with unreadable open limits. The full button fits inside the first 600 points of rendered content in those samples and when all seven sources are unavailable. These measurements exclude navigation bars and safe areas.

Five new cooldown tests failed on the previous branch tip. A separate test caught a regression in the first proposed fix when all 20 simulated monitor slots were occupied. The combined repair passed all 92 tests in FlintDelayedBlockTests. The checks cover a deleted rule retaining its last retry after a failed clear, clean removal after retry, accurate status for damaged records and another rule staying blocked as a slot becomes available.

Five more delayed-block tests reproduced failures on `d0aa071` before the trigger-confirmation repair, and a sixth test reproduced a second-pass race on the initial draft where a concurrent re-arm could still be retired. The combined fix at `6617947` passed all 98 tests in FlintDelayedBlockTests and 1,966 tests overall with one signed-host skip and zero failures. The checks cover unverified exit preservation, intervening Emergency Pass latching, concurrent live-lock preservation across both retirement passes, sticky shield uncertainty and fresh exit writes.

Five mixed-status, stale-snapshot and tier-labeling tests reproduced 37 assertion failures on `ed52f71` before the Today and Apps status repair. After the fix at `f4710d1`, all 57 focused UI and layout tests passed with zero runtime UI warnings, and the full iOS gate passed 1,971 tests with one signed-host skip and zero failures. The checks cover healthy enforcing siblings staying visible during degraded states, stale snapshots dropping to unavailable, missing-domain headline parity, free Instagram preset Hardcore copy versus Pro cooldown copy, overlap callouts and large-text app headers. Visually confirm the live Apps list chevron alignment at the largest text size alongside native picker and VoiceOver checks.

Two more delayed-block tests reproduced 9 assertion failures on `8b71214` before the exit-repair adjustment, and the focused simulator pass caught a regression on persistent shield-write failures before restricting `taintedHealthyBlockID` to confirmed unhealthy clears. At `ef6b735`, all 100 tests in `FlintDelayedBlockTests` passed and the full iOS gate passed 1,972 tests (1,973 executed) with one signed-host skip, zero failures and zero runtime UI warnings. The checks cover transient monitor or Screen Time authorization loss during exit cleanup and flagging a replaced active block for repair when exit restore fails under a busy ledger lock.

Four new usage-cooldown regression tests reproduced 24 assertion failures on `a6e1f48` before the capacity clear-commit, state-revision ABA and unavailable-pass preservation repair, and a fifth test verifies legacy cooldown JSON decoding without the new revision field. After independent static review and the fix at `07a6664`, all 105 tests in `FlintDelayedBlockTests` and all 40 tests in `FlintUsageCooldownPolicyTests` passed, and the full iOS gate passed 1,977 tests (1,978 executed) with one signed-host skip, zero failures and zero runtime UI warnings.

Two more delayed-block regression tests reproduced 28 assertion failures on `357b5d1` across non-write-failure exit paths and busy-lock finished-owner cleanup. After the fix at `8faee68`, all 107 tests in `FlintDelayedBlockTests` passed and the full iOS gate passed 1,979 tests (1,980 executed) with one signed-host skip, zero failures and zero runtime UI warnings. The checks cover preserving a concurrently armed live block across transient preservation or mixed unhealthy-clear exit paths while keeping persistent shield-write rollback intact, and marking cleanly-finished replacement or self owners for repair when a stale shield clear fails under a busy ledger lock.

Five delayed-block regression tests (four new plus expanded busy-lock coverage) reproduced 41 assertion failures on `f009511` across busy-lock preservation, grace-phase clear failures, mixed shield-write and preservation retries, unavailable pass-gate retirement and during-cleanup replacement takeovers. After the fix at `07663a7`, all 111 tests in `FlintDelayedBlockTests` passed and the full iOS gate passed 2,001 tests (2,002 executed) with one signed-host skip, zero failures and zero runtime UI warnings.

Ten new/updated Focus Session and Pomodoro anti-bypass tests plus one delayed-block `observeArmed` sister-site test reproduced failures on `f539c4f` before the fixes (9/10 session/boot tests + 1/1 `observeArmed` test red; the new policy rest-window type test was verified after adding `FlintPlannedRestWindow`). After integrating `b4f2903` (Focus Session and Pomodoro anti-bypass guards), `52ec586` (delayed-block `observeArmed` unconfirmed-exit `needsRepair` latching), and `3b4b1cf` (hosted Glance layout assertions, full legacy ActivityKit decode checks, and `.timeLimit` Pro cooldown overlap shield copy), all 10 tests in `FlintSessionAntiBypassTests`, all 112 tests in `FlintDelayedBlockTests`, all 30 tests in `FlintGlanceTests`, and all 31 tests in `ShieldCopyTests` passed, and the full iOS gate passed 2,012 tests (2,013 executed) with one signed-host skip, zero failures and zero runtime UI warnings.

Independent review remains open for the Focus Session and Pomodoro anti-bypass guards at `b4f2903`, the delayed-block `observeArmed` repair latching at `52ec586`, the tightened Glance/shield test coverage at `3b4b1cf`, and interrupted preset recovery. Confirm Emergency Pass placement and VoiceOver order in a live sheet. The simulator run used iOS 27.2. The linker warned that the XCTest libraries require iOS 17 while the test target specifies iOS 16. Verify the paired editors through Save and Cancel with the native app picker. Simulator results cannot establish how iOS delivers callbacks or applies shields on a phone.

## Device checks remain separate

Use the [physical-device acceptance plan](../acceptance/device-acceptance-plan.md) when a dedicated test window is authorized. Verify the signed host, Screen Time authorization, repeated usage thresholds, a delayed Shortcut while the app is closed, release with overlapping restrictions, restart, emergency recovery and the PIN cover in the app switcher. Check the native picker, keyboard, VoiceOver, light and dark appearance on hardware. Never infer these results from a simulator run.
