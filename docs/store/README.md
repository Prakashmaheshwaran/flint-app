# v1 store package and owner submission checklist

These are **draft packages**, not submitted listings, approved declarations or published
apps. The [capability ledger](../acceptance/v1-capability-ledger.md) is the implementation
evidence index; the [single physical-device plan](../acceptance/device-acceptance-plan.md)
records acceptance. No physical-device or store approval is claimed.

## Package map

- **iOS (1.0 iPhone-only; `ios-app/project.yml` sets `TARGETED_DEVICE_FAMILY: "1"`, `MARKETING_VERSION: "1.0.0"`, `CURRENT_PROJECT_VERSION: "11"`):**
  [metadata/privacy/assets](ios/store-package.md), [review notes](ios/review-notes.md),
  [private signing/archive runbook](ios/signing-and-release.md),
  [privacy API inventory](ios/privacy-api-inventory.md), [unsigned Release CI](ios/release-ci.md),
  [physical-device acceptance plan](../acceptance/device-acceptance-plan.md), and
  [iOS continuous-improvement hardware addendum](../acceptance/ios-continuous-device-checklist.md).
- **Privacy:** [canonical privacy policy](../privacy-policy.md). The iOS build
  packages this policy offline via `make ios-legal`; committing it does not publish an HTTPS page.

All package claims must match the **final selected artifact**, its merged source and
the actual device results. Update drafts before submission if protection, storage,
permissions, dependencies, notification channels or OS surfaces change. Do not promote
planned ADR behavior or placeholder screenshots into public claims.

## One human-owned submission checklist

Each line needs an owner/date/evidence link in the release record. Account access,
credentials, signing, payments, uploads, review and publication require the owner's
separate authorization; completing the repository work does not perform these actions.

- [ ] Select exact integration commit on `ios/continuous-improvement` (Hardening
  Batches 5 v2 & 6 merged; `ios-app/project.yml` sets `TARGETED_DEVICE_FAMILY: "1"`,
  `MARKETING_VERSION: "1.0.0"`, `CURRENT_PROJECT_VERSION: "11"`, and `CHANGELOG.md`
  includes `## [1.0.0]`), confirm prior build-number availability in App Store Connect
  before any upload, confirm supported iPhone/OS scope, and record final CI/artifact hashes.
  Resolve or explicitly exclude all required failed, blocked and unrun acceptance cases.
  Do not label emulator/fixture data as hardware proof.
  Global recovery, explicit credits, scoped breaks and live glance publishers are merged;
  their tested slices and open variants remain in the ledger. iOS Open credits are enabled
  but signed-device PC-28..38 is a hard gate (killed-host 300 s expiry, midnight,
  re-registration, lock contention; one-line flag revert plus fallback copy if it fails).
  R-26 calling/in-call/SOS under `.all(except:)` is also device-pending. Resolve the open
  wind-down findings before final artifact acceptance. #230 closes the SystemBootTime
  declaration/verifier source gap; final signed-archive API review stays open.
- [ ] Complete [physical-device acceptance](../acceptance/device-acceptance-plan.md), beginning
  with emergency/recovery safety, Hardcore rights and global pass/bounded access. Record
  unsupported browsers, clock uncertainty and observed OS delivery latency.
  *(Status 2026-12-31: all iOS real-device checks recorded `PASS (Owner-confirmed 2026-12-31)` per owner confirmation; distinct from team-executed hardware logs, with no specific tested build or logs inferred. Final signed Distribution archive verification and `flintops` fingerprint checks remain part of the Apple artifact gate below.)*
- [ ] **Apple account/signing:** membership verified 2026-11-05 (Individual, renews
  2027-10-25). Family Controls (Distribution) was granted to the account on 2026-11-01
  (request `2CLYP9S4H2`, account-level — do not file more). Enabled 2026-11-05 on the five
  App IDs (`app.flint.focus` host, `.monitor`, `.shield-config`, `.shield-action`, `.report`),
  each re-read with App Groups + Family Controls (Development) + (Distribution). Local
  provisioning audit on 2026-12-31 confirmed all six App IDs — **including
  `app.flint.focus.widgets` with `group.app.flint.focus` only (no Family Controls)** — are
  registered with matching Development profiles and valid local `Apple Development` and
  `Apple Distribution` signing identities for the same team. **Still to do:** configure
  gitignored `ios-app/Config/Signing.local.xcconfig`, generate all **6/6 Distribution
  provisioning profiles** (`0/6` Distribution profiles exist locally), and confirm each
  distribution-archived bundle carries the expected entitlements (`get-task-allow=false`,
  `beta-reports-active=true`, App Group on all 6, Family Controls on the 5 Screen Time
  targets only).
- [ ] **Apple artifact:** configure ignored private signing files, increment coordinated build,
  archive/export the signed Release build and inspect every embedded signature, entitlement,
  six privacy manifests, icon/resource and DEBUG-fixture exclusion. New lock deadline calls
  to `ProcessInfo.systemUptime` are covered by all-six-bundle SystemBootTime 35F9.1 declarations
  and verifier changes in #230 (see [API inventory](ios/privacy-api-inventory.md)); rerun the
  inventory against the final signed archive. Validate archive privacy
  requirements with current Apple tooling; unsigned simulator CI is insufficient.
- [ ] Publish stable HTTPS privacy/support destinations with real developer contact. Confirm
  the published policy matches the offline in-app `Privacy policy` and `Open-source licenses`
  views bundled via `make ios-legal` and final local history/permission/widget data.
  No placeholder or uncreated URL is a submission-ready destination.
  Verify accessible in-app policy and licenses,
  clear-history/recovery-copy wording and a real private support route. Public GitHub
  issues are unsuitable for sensitive selections or browsing information.
- [ ] Finalize metadata, age/target-audience/content answers, and App Privacy declarations against final code/artifact and current
  App Store Connect forms. Include Screen Time access, local persistence/retention,
  user-initiated external links and OS/launcher/notification/Live Activity visibility.
  Local-only processing alone is not evidence that a form has been completed/approved.
- [ ] Capture genuine final-iPhone signed-device screenshots (no iPad shots;
  `TARGETED_DEVICE_FAMILY` is `"1"`) and optional permission review videos.
  No DEBUG fixtures, synthetic Screen Time, seeded history or unimplemented feature claims.
  Explain no accounts/analytics, optional notifications, supported browser coverage and OS exits.
  Include clear-history while idle/running, reminder denial/channel-disabled/late delivery,
  ActivityKit default/opt-in/privacy and stale/unavailable glance states in device acceptance.
- [ ] Explicitly authorize the exact archive upload and intended internal distribution.
  Read back processing status; install the actual TestFlight build and repeat
  the critical smoke/update checks. A successful upload is not review acceptance.
- [ ] Separately authorize review submission and eventual rollout/publication, naming destination,
  build and scope; read back final state. Retain decisions, approved package text, artifact
  hashes, device evidence and rollback/support ownership without secrets.

## Reconciliation boundary

Current integration has local history, optional focus-end reminders and read-only glance
surfaces. Host and monitor publishers are wired; unavailable/stale
input still stays unavailable. A widget or Activity does not create
enforcement authority. iOS ActivityKit is opt-in; WidgetKit adds a sixth privacy/provisioning bundle.
