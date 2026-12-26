<div align="center">

<img src="design/app-icon.svg" width="88" height="88" alt="Flint logo" />

# Flint — Peak Focus

**Free native focus tools, built in the open.**

App blocking, recurring schedules, Time/Open Limits and local focus history for
iPhone. All protection tiers are free. Release builds are local-first,
require no account and include no analytics SDK.

</div>

## Screenshots

<table>
  <tr>
    <td align="center" width="50%">
      <img src="docs/images/screenshots/ios-today.jpg" width="320" alt="Flint on iPhone: Today screen with focus history and Screen Time setup" /><br />
      <sub><b>iPhone · Today</b></sub>
    </td>
    <td align="center" width="50%">
      <img src="docs/images/screenshots/ios-rules.jpg" width="320" alt="Flint on iPhone: Rules screen with schedules, Sleep and app limits" /><br />
      <sub><b>iPhone · Rules</b></sub>
    </td>
  </tr>
</table>

Simulator captures. They do not demonstrate Screen Time authorization,
shield delivery, or background survival.

## v1 status

The v1 integration landed on `main` through
[PR #69](https://github.com/Prakashmaheshwaran/flint-app/pull/69) on November 2, 2026.
The [capability acceptance ledger](docs/acceptance/v1-capability-ledger.md) records
the integration's evidence checkpoint. It separates merged implementation,
unit tests, iOS UI fixtures and physical-device
acceptance. **No physical-device enforcement verification is claimed.**

Merged v1 work includes shared session/rule authority, scoped ordinary breaks, global
60-minute Emergency Pass recovery, explicit five-minute Open credits, local history confidence fixes, and live read-only glance publishers.
These have bounded source/test/emulator evidence; the ledger records open red-team variants.
iOS Open credits are enabled but remain a **hard pre-release signed-device gate**.
Missing/stale widget authority still reports unavailable.

Hardcore is a finite commitment with rules for early changes in Flint, expiry and an
available Emergency Pass. OS emergency and permission-recovery controls remain reachable.
iOS removal
restriction requests are device-wide and authorization-dependent; consent/runtime and
signed-device acceptance are tracked separately in the ledger. [ADR-012](docs/architecture/protection-contract.md)
defines the intended per-cause rights and seven-days-after-use pass policy; the ledger
states which live paths have adopted them. Do not infer full contract compliance from
a persisted tier label or a pure policy test.

Recurring weekday schedules have no Flint-imposed count cap. iOS still has a finite,
undocumented registration pool and surfaces validation failures/refusals. Arbitrary
future date-specific starts and a full repeated Pomodoro chain are not implemented at
this checkpoint. Open-credit semantics and any remaining live migration gaps are
listed in the ledger.

## Get Flint

- **App Store:** submission and published availability are not established
  by this integration branch. Signing, hardware acceptance, uploads and review remain
  [human-owned gates](docs/store/README.md).

## How it works

- **iOS 16+:** Swift/SwiftUI with FamilyControls, ManagedSettings and DeviceActivity.
  The host, four Screen Time extensions and a WidgetKit extension share only their
  declared resources. Simulator builds/UI fixtures do not prove real authorization,
  shields, report delivery or callback timing.
Local session history drives focus totals; a start/deadline alone is **Unconfirmed**, with
no completion or streak credit. Uncertain gaps reduce a conservative focus bound. Screen
usage stays separate and never becomes fabricated focus or time saved. History, rules and other local data
are described in the [privacy policy draft](docs/privacy-policy.md). Notifications and
widgets can expose chosen session names and local summaries on OS surfaces.

## Building

```sh
make help
make env
make ios-gen       # generate ios-app/Flint.xcodeproj from project.yml
make ios-build     # unsigned simulator build
make verify-ios    # native unit/build/privacy/Release gates
```

iOS requires macOS, full Xcode 15.3+/Swift 5.10+ and XcodeGen. Configure signing privately
through the [iOS release runbook](docs/store/ios/signing-and-release.md); never hand-edit
the generated Xcode project. See the
[iOS README](ios-app/README.md) and
[contribution rules](AGENTS.md) for platform gates and device ownership.

## Documentation and contribution

Start with [docs](docs/README.md), the [v1 plan](docs/roadmap/v1-build-plan.md),
[acceptance ledger](docs/acceptance/v1-capability-ledger.md) and
[physical-device checklist](docs/acceptance/device-acceptance-plan.md).
Dated research and verification remain historical evidence, rather than a current
feature promise. See [CONTRIBUTING](CONTRIBUTING.md), [CODE_OF_CONDUCT](CODE_OF_CONDUCT.md)
and [SECURITY](SECURITY.md).

[MIT](LICENSE). Forks need their own identifiers and authorized signing/entitlement setup.
Flint is not affiliated with or endorsed by Opal; historical comparison research is linked
for provenance and has not been refreshed as current competitor pricing or availability.
