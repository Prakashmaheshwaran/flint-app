# Flint iOS review notes and device review script — draft

Prepared 2026-10-28; refreshed 2026-12-29 against `ios/continuous-improvement`
(iPhone-only 1.0 launch-readiness freeze; Hardening Batches 5 v2 & 6 merged;
`ios-app/project.yml` set to `TARGETED_DEVICE_FAMILY: "1"`, `MARKETING_VERSION: "1.0.0"`,
`CURRENT_PROJECT_VERSION: "11"` with prior build-number availability still requiring
confirmation in App Store Connect before upload).
Original D6 baseline was `fa190e9df96f61c13ea651ee39cae6f68057f0c6`. Companion:
[store metadata, privacy justification, age-rating rationale, and shot-list](store-package.md).
No Apple account was accessed, no entitlement request was submitted, and no
signed build, TestFlight upload, or physical-device behavior was verified by this draft.
All unchecked gates below remain open. Human-owned identity/contact information,
credentials, certificates, profiles, and account evidence must stay out of git.
Use the [central owner checklist](../README.md),
[single risk-ordered physical-device plan](../../acceptance/device-acceptance-plan.md) (`D01`–`D35`),
and [iOS continuous-improvement hardware addendum](../../acceptance/ios-continuous-device-checklist.md) (`CI-A01..CI-C05`, `CI-B5-01..CI-B5-03`, `CI-B6-01..CI-B6-05`).
The R-steps below are platform review detail, not a second set of completed results.

**Not submission-ready:** global recovery, explicit timed credits, scoped breaks, live
status publication, offline bundled Privacy Policy (`FlintLegalDocument.swift`), and
Hardening Batches 5 v2 & 6 are merged. R-12 Open acceptance is enabled but signed-device PC-28..38
(killed-host 300 s expiry, midnight, re-registration, lock contention) is a hard pre-release
gate, with a one-line flag revert plus fallback shield copy on failure. R-26 calling/
in-call/SOS under `.all(except:)`, open wind-down red-team variants, and corrupt/installing-owner
guard retention R08-08 remain gates. #226 removal-consent runtime
and #230 all-six SystemBootTime declarations/verifier are merged; signed validation remains. All R-steps below remain unrun; source/fixture results do not complete them.

## Before these notes can be submitted

- [ ] Lane B's final iOS enforcement changes and acceptance evidence are linked,
  including ADR-012 semantics, Safari lifecycle, monitor failure, permission loss,
  overlap arbitration, bounded Open Limits, and session expiry after host death.
- [ ] Lane F's real local-event history/Insights evidence is linked; final UI and
  listing make only supported history/completion/report claims.
- [ ] Re-inventory [required-reason APIs](privacy-api-inventory.md) in the final signed
  archive, including #230's SystemBootTime 35F9.1 declarations in all six bundles;
  unsigned CI is source/package evidence only.
- [ ] The final Release archive is inspected for all six shipping bundles,
  required-reason privacy manifests, AppIcon/resources, correct version/build,
  absence of DEBUG preview fixtures, and distribution-signed entitlements.
- [ ] A human Account Holder confirms approval/provisioning coverage for each of
  the six identifiers below, the intended signing team, and shared App Group;
  Family Controls approval is required for the host and four Screen Time extensions.
- [ ] Owner-approved physical iPhone runs pass the script below on the
  exact candidate; attach private evidence references, not sensitive data.
- [ ] `docs/privacy-policy.md` is synced into `ios-app/Flint/Resources/Legal/privacy-policy.md`
  via `make ios-legal`, and public HTTPS privacy/support URLs work without login and
  match the bundled policy and final app links.
- [ ] The owner supplies App Review contact name/email/international phone in
  Connect, finalizes age-rating answers, verifies screenshots and privacy labels,
  selects the processed build, and authorizes submission/release separately.

Do not treat a draft PR, green CI, simulator screenshot, or these notes as an
accepted store package. Keep notes in draft until the release owner resolves the
gates; do not send Apple a workflow that relies on unresolved behavior.

## App Review Notes field — proposed text

The following block is intended for the Connect Notes field **only after** the
gates pass and the actual candidate has been checked. It is not a claim that
the workflow below passed at this baseline. Edit screen labels/durations to the
tested candidate and remeasure its UTF-8 byte length before owner submission.

```text
Flint is a local-first focus utility for an individual's own iPhone. There is no Flint account, login, subscription, or purchase needed to use its protection levels. Sign-in required: No. Apple system authorization is separate from a Flint account.

Please review Screen Time behavior on a physical iPhone. Launch Flint, tap Get started, then Allow Screen Time and approve Apple's individual authorization prompt. If access is denied, Flint offers Open Settings and Check access again. In iOS Settings, review Screen Time > Apps with Screen Time Access for Flint, then return. A simulator cannot demonstrate restrictions or real Screen Time reports.

For a short review: open Today > Start focus, use Apple's picker to select one nonessential test app, choose 25 minutes, press minus twice for 15 minutes, choose Easy, then begin. Open the chosen app to see the system shield. Return to Flint and use End session; confirm that the test app opens again. Keep essential calling, Settings, and safety apps out of the selection.

The host uses Family Controls and Managed Settings. Four Screen Time extensions monitor activity boundaries, configure the shield, respond to shield buttons, and render Device Activity reports. A separate WidgetKit extension supplies read-only widgets and the opt-in Live Activity, with Lock Screen and StandBy surfaces redacted while locked. All five Siri and Shortcuts actions (checking status, starting sessions, Pomodoro or delayed blocks, and stopping sessions) require device unlock on a locked iPhone. Selection tokens and settings are shared locally through group.app.flint.focus. Local focus events drive session history separately from report values, which stay in the report extension. New installs may have no report data; a missing report must not be read as zero activity.

Use Easy for this short review. Screen Time permission remains revocable in iOS Settings. Review the final in-app tier, end-time and recovery disclosures before testing other protection levels. The app-open PIN is separate from Apple's Screen Time passcode; no preconfigured PIN is supplied. Optional focus reminders describe the planned end time, not proof of completion or uninterrupted protection. Widgets and Live Activity open Flint and do not change protection.

The Privacy policy is bundled offline in You > Privacy policy, and the About link opens an external browser. Core focus behavior does not require a Flint server. Public support/privacy destinations and the App Review contact are supplied in their dedicated App Store Connect fields.
```

Apple's [platform version reference](https://developer.apple.com/help/app-store-connect/reference/app-information/platform-version-information/)
limits App Review Notes to 4,000 bytes. Do not put test Apple IDs, a device PIN,
passcode, signing credentials, or a fabricated reviewer login in this field.
Use the dedicated human-owned contact fields. No attachment or review video is
claimed; if Apple requests one, the owner can capture the actual candidate and
review its privacy before supplying it.

Refreshed Notes block measured at **2,565 UTF-8 bytes**.
Any edits require a fresh byte count; the block is ASCII.

## Real-device review and acceptance script — not executed

Run manually on owner-approved test hardware using a signed candidate. This is
a checklist for reviewer reproducibility and release acceptance, not permission
for this worker to grant Screen Time, alter personal device settings, or upload
a build. Use the OS's native interactions; do not use DEBUG launch arguments.
Prefer a dedicated test device with no important personal data or existing rules.
Do not configure someone else's Screen Time passcode, consume a personal pass,
delete data/apps, or leave any removal restriction active on a shared device.

For **each R-step**, record pass/fail/blocked/not-run, candidate commit/build,
archive hash, device model/OS, start/end time, action/expected/actual result, and
private evidence location. A “not-run” is not a pass. An unresolved enforcement,
cleanup, or safe-exit failure blocks the corresponding public claim and submission.
Lane B/J acceptance cases and ADR-012 take precedence if this draft becomes stale.

### R1 — Identity and clean start

Owner records the signing team, distribution entitlement evidence for the host
and all extensions, installation method, version/build, and minimum/current-OS
coverage. Confirm a Release candidate without preview flags or seeded session,
authorization, report, or history data. Record any pre-existing Screen Time
settings that can affect results. Have an unselected test app and essential
calling/Settings access available. Do not perform destructive reset for this test.

### R2 — Onboarding and permission recovery

Launch → Get started. Observe the Screen Time explanation; first cancel/deny the system
request and confirm Flint does not claim protection is active. Use its denied
recovery guidance; iOS Settings → Screen Time → Apps with Screen Time Access
may vary by OS. Return and choose Check access again. With explicit device-owner
approval, allow **individual** access and confirm the actual status updates.
Test the optional Not now path separately; no server login should appear.
Source entry points:
[onboarding](../../../ios-app/Flint/Features/Onboarding/OnboardingView.swift),
[authorization](../../../ios-app/Flint/Features/Authorization/AuthorizationModel.swift),
[denied recovery](../../../ios-app/Flint/Features/Authorization/AuthorizationControls.swift).
Never classify a fake authorized UI as system approval.

### R3 — Real selection and a stoppable session

Today → Start focus → Apple picker. Select one nonessential test app, no essential
apps or broad categories. Save a benign group name, choose the 25-minute preset,
then press minus twice to reach 15 minutes; choose Easy and begin. The baseline's
minus control reduces duration by five minutes per press. Record countdown, actual selected
app shield, and access to the unselected app. End session in Flint and verify
the selected app is accessible. Reopen Flint and confirm the saved selection
and group persist. A selected website token is a separate test in R6.
Source: [duration presets](../../../ios-app/Flint/Features/Today/StartFocusSheet.swift),
[duration decrement](../../../ios-app/Flint/Features/Today/StartFocusSheet.swift),
[start sheet](../../../ios-app/Flint/Features/Today/StartFocusSheet.swift),
[saved groups](../../../ios-app/Flint/Features/Sessions/SessionViewModel.swift),
[session exits](../../../ios-app/Flint/Features/Today/SessionView.swift).

### R4 — Extension behavior and timed expiry with the host closed

Start another timed Easy session with the same test selection. Launch the selected
app to confirm a real system shield and its actual button behavior; record pixels
and access outcome, not just callback success. Close/terminate the Flint host
while the session is active, wait through its real end time, then verify that
the test app opens **before relaunching Flint**. Also test reboot across expiry
on dedicated hardware and after relaunch; distinguish background release from
foreground reconciliation. Verify no stale restriction/removal guard remains.
Source roles:
[monitor](../../../ios-app/Extensions/DeviceActivityMonitorExtension/FlintMonitor.swift),
[shield configuration](../../../ios-app/Extensions/ShieldConfigurationExtension/FlintShieldConfiguration.swift),
[shield action](../../../ios-app/Extensions/ShieldActionExtension/FlintShieldAction.swift).
Actual reliable expiry remains lane B + physical evidence, not a D6 finding.

### R5 — Optional stronger protection and controlled exit

Only on a consenting owner's test device, with known recovery access and an
available Emergency Pass: read the final Hardcore disclosure, choose a bounded
duration and the same single nonessential app. Verify app-deletion restriction
is a separate opt-in, not an automatic consequence of choosing Hardcore. With
it off, deletion remains available. Before opting in, verify device-wide scope,
the exact end, pass availability and reachable recovery/permission controls.
Verify it is requested only by an eligible active, armed, finite Hardcore
commitment, with unavailable/failed arming shown honestly; a saved inactive
template or unknown time must not enable it. Observe deletion availability
without completing deletion. Check ordinary stop/edit/replacement behavior
against [ADR-012](../../architecture/protection-contract.md) across UI,
Shortcuts and Focus, including another active owner's continuing guard.

Exercise the in-app Emergency Pass explicit confirmation/hold once. It must
list every affected commitment, the 60-minute global recovery end and next
pass time before committing use. Verify transient sessions end, eligible rules
pause without losing counters/templates, and owned shields/guards/Safari
restrictions release. After recovery only naturally active causes resume;
explicit “Resume protection now” ends recovery without refunding the pass.
Capture “Available” or the next date/time/zone **seven days after committed
use**, plus any clock uncertainty. There is no Monday refill or accumulated
bank; do not reset defaults or change the clock to replenish it. Link lane B's
automated transaction evidence for failed/ambiguous writes and crash/retry
without double spending; those fault cases are not App Review device actions.
Global pass source is merged; the retained-predecessor variant and all physical recovery
observations remain pending in the ledger. These are requirements, not results.

In a separate timed run, verify expiry releases the guard with the host closed.
Home, emergency calling and OS permission controls must stay reachable without
a pass. Record the actual observed state; a code assignment is not proof the
OS applied or released deletion restriction.
Confirm Settings withdrawal of authorization and subsequent honest UI state as
an owner-approved recovery test. Never rely on an unverified PIN bypass or an
unproven claim that withdrawal instantly clears every restriction.
Source: [derived guard policy](../../../ios-app/Packages/FlintCore/Sources/FlintCore/FlintRemovalGuard.swift),
[pass implementation](../../../ios-app/Packages/FlintCore/Sources/FlintCore/FlintEmergencyPassController.swift),
[app PIN](../../../ios-app/Packages/FlintCore/Sources/FlintCore/FlintPIN.swift).
#226 source includes default-off captured consent, pending-off/overlap/migration behavior;
legacy finite sessions lose the old guard on successful upgrade reconcile, with no retroactive
capture. R08-08 must observe corrupt/installing-owner retention beyond the finite end and
positively committed pass release; no physical `denyAppRemoval` behavior has been proved.

### R6 — Every additional enforcement claim

Lane B supplies the exact signed-device cases for recurring schedules (including
overnight/overlap/DST), time-limit thresholds/reset, Safari domain/content/Private
Browsing lifecycle, permission revocation, monitor registration failure, clock
changes, and startup reconciliation. For each, record actual block and release,
not just an enabled toggle. For enabled Open credits, signed-device PC-28..38 must observe a charged grant,
300 s expiry/re-shield with Flint killed, midnight clipping, re-registration and lock
contention, plus no charge through an independent restriction. If this gate fails,
revert `FlintOpenCredit.shieldAcceptanceEnabled` and restore fallback copy before release.
For new/legacy Allow Lists verify Phone/default calling/in-call/SOS under `.all(except:)`;
R-26 moves to option B if those screens are shielded.
Focus filter, Shortcuts, Sleep, Pomodoro rounds, and one-shot future scheduling
must each have their own completed acceptance case before appearing in review
notes/screenshots/copy. Website picker tokens and Safari content settings are
different mechanisms; record browser/OS and avoid an all-browser promise.

### R7 — Reports, history, completion, and privacy

Open Insights on a fresh install: it must tolerate missing/empty reports without
inventing usage. Generate modest real test usage, then inspect the report inside
the DeviceActivityReport extension. Record whether data actually appears and
which range is displayed. Exercise a real session completion, interrupted/early
stop, and relaunch; compare Today/Complete/history with lane F's local events.
Do not seed statistics to make screenshots attractive. Source at this baseline:
[report aggregation](../../../ios-app/Extensions/DeviceActivityReportExtension/TotalActivityReport.swift),
[report-private model](../../../ios-app/Extensions/DeviceActivityReportExtension/ActivitySummary.swift),
[durable focus history](../../../ios-app/Packages/FlintCore/Sources/FlintCore/FlintHistoryStore.swift),
[history-driven completion](../../../ios-app/Flint/Features/Sessions/SessionViewModel.swift).
With network unavailable, verify core focus/exit and local-state behavior; test
public support/privacy links separately online. Use final archive inspection and
appropriate runtime observations to check that no Flint data-upload path was
added; offline success alone does not prove Data Not Collected.

### R8 — Restore safe state and package evidence

End any active test session, disable test rules/limits and optional Safari
settings through supported controls, and verify selected apps/sites and device
app-removal availability actually recover. Leave the test device without an
unexpected shield, PIN, schedule, or guard; if recovery fails, stop and escalate
to lane B/owner with the exact state. Do not blindly repeat state-changing input.
Record final permission state agreed with the owner. Repeat relevant steps across
supported iPhone sizes (375pt compact and current iPhone), VoiceOver, and Dynamic Type
up to AX5; 1.0 targets iOS 16+ on iPhone only
([project.yml](../../../ios-app/project.yml) sets `TARGETED_DEVICE_FAMILY: "1"`).
Capture only approved real
screens from the companion shot-list. Human archive/export validation, upload,
processed TestFlight installation and store submission remain separate gates.

## Family Controls distribution entitlement — granted

Apple's [entitlement request guide](https://developer.apple.com/documentation/familycontrols/requesting-the-family-controls-entitlement)
requires the Account Holder to request distribution access. The current form is
account-level: one request (ID `2CLYP9S4H2`, filed 2026-11-01 by the owner's
team) covered the app and its Screen Time extensions, and Apple assigned
the Family Controls (Distribution) entitlement to the account on 2026-11-01. Do
not file further requests unless Apple asks for one by bundle ID.

The grant makes the capability *available* per App ID. On 2026-11-05
**Family Controls (Distribution)** was enabled on each of the five App IDs below
(re-read alongside App Groups and the development capability). No provisioning
profiles exist yet; automatic signing creates them on the first signed build.
Declaring the entitlement in source does not demonstrate that a profile carries
it — inspect each archived bundle's embedded profile.

The request draft below is kept as the record of what was submitted.

### Exact request inventory

1. **Flint host:** `app.flint.focus` —
   [project.yml](../../../ios-app/project.yml);
   [host entitlements](../../../ios-app/Flint/Flint.entitlements).
   Requests individual authorization, presents the picker, and stores user rules.
2. **DeviceActivityMonitorExtension:** `app.flint.focus.monitor` —
   [project.yml](../../../ios-app/project.yml);
   [monitor entitlements](../../../ios-app/Extensions/DeviceActivityMonitorExtension/Monitor.entitlements).
   Handles activity intervals/thresholds and intended shield lifecycle.
3. **ShieldConfigurationExtension:** `app.flint.focus.shield-config` —
   [project.yml](../../../ios-app/project.yml);
   [shield configuration entitlements](../../../ios-app/Extensions/ShieldConfigurationExtension/ShieldConfig.entitlements).
   Supplies the system shield's appearance and text.
4. **ShieldActionExtension:** `app.flint.focus.shield-action` —
   [project.yml](../../../ios-app/project.yml);
   [shield action entitlements](../../../ios-app/Extensions/ShieldActionExtension/ShieldAction.entitlements).
   Responds to shield actions under the user's local rules.
5. **DeviceActivityReportExtension:** `app.flint.focus.report` —
   [project.yml](../../../ios-app/project.yml);
   [report entitlements](../../../ios-app/Extensions/DeviceActivityReportExtension/Report.entitlements).
   Renders Apple-supplied usage information inside the report extension.

6. **FlintWidgetsExtension:** `app.flint.focus.widgets` — the display-only
   WidgetKit extension also renders the opt-in Live Activity. It reads local
   status/history snapshots and opens Flint; it does not arm protection or render
   Device Activity reports. It needs `group.app.flint.focus` and its own
   signing/provisioning association, **not** the Family Controls entitlement.

These are six shipping bundles; `app.flint.focus.tests` remains a test bundle.
App Intents/Focus filters remain in the host. The host and four Screen Time
extensions declare `com.apple.developer.family-controls` and the App Group;
the widget declares only the App Group. The group is not another bundle ID or
a claim of an approved portal record. Enable Family Controls (Distribution)
only on the five App IDs that use it; the widget App ID gets the App Group only.

### Purpose text for the owner to adapt to each request

```text
Flint is a native, local-first focus utility for people who choose to manage distractions on their own iPhone. We request Family Controls distribution access for the host app and each of its four Screen Time extensions. The authorization flow uses FamilyControlsMember.individual with the device owner's approval; this is not remote parental supervision or enterprise device management.

The host app (app.flint.focus) presents Apple's activity picker and lets the user configure focus sessions, schedules, and limits. The monitor (app.flint.focus.monitor) handles Device Activity callbacks for restriction lifecycle. The shield configuration extension (app.flint.focus.shield-config) provides the system shield's presentation. The shield action extension (app.flint.focus.shield-action) handles actions under the local protection rules. The report extension (app.flint.focus.report) renders Device Activity reports within its extension boundary.

Opaque selections and app-defined settings are shared locally using group.app.flint.focus. The iOS source has no Flint account, analytics SDK, advertising SDK, or app-owned data-upload client. Screen Time report values are not exported to the host or a Flint server. All protection levels are available without a payment gate.

Managed Settings implements the restrictions selected by the user. Screen Time permission remains revocable in iOS Settings. We will supply final signed-device demonstration steps, the actual verified restriction and recovery scope, public privacy/support destinations, and any further information requested during review. This purpose text must be reconciled with the selected release's completed protection acceptance before it is sent.
```

This is preparatory purpose text, not a statement that the stronger-session
lifecycle, final policy, or physical demonstration is accepted. Before sending,
the owner must reconcile the text with lanes B/F and the exact release build,
replace the final paragraph with observed exit behavior if it changes, and
provide any requested developer/team/contact fields privately. Use the role
description for the specific identifier on each live form; do not imply approval
for extensions follows automatically from approval for the host.

### Human-owned account and signing follow-through

Follow the [single owner checklist](../README.md#one-human-owned-submission-checklist),
using the six-bundle inventory above and the [signing runbook](signing-and-release.md).
No portal mutation, signed archive, upload, review submission or publication is performed
or authorized by this draft.

## D6 validation boundary

This lane changes only this document and `store-package.md`. Verification is
limited to source-anchor inspection, metadata/Notes lengths, exact bundle-ID and
entitlement matching, local Markdown links, and whitespace/diff review. No heavy
builds, simulator/emulator sessions, device permission actions, screenshot
fabrication, or account actions are needed to validate these drafts. The PR
description records the measured values and source commit; later release evidence
must be supplied by its owning lanes and the human release owner.
