---
name: flint-dev
description: Use when implementing or verifying changes in Flint's native iPhone app, including its build, device, and local gate loop.
---

# Flint development loop

Read `AGENTS.md`, then orient with `make help` and `make env`. Use `make help`
for current targets and override options rather than duplicating their mechanics.

Use OpenBot for coordination and Git for separate checkouts. On this Mac
follow the local resource guardrails in `AGENTS.md`. Verify the current branch,
uncommitted files and simulator identity before starting. Run `make verify-ios`
for local build and unit tests. Keep the single approved iPhone 17 simulator
available for one task at a time. Do not run disposable UI tests on a shared
simulator. The Orca steps below only apply to hosts with Orca installed.

1. Inspect the branch and preserve unrelated work. Build the affected platform with
   `make ios-build`. Generate iOS projects through `make ios-gen`;
   never hand-edit `ios-app/Flint.xcodeproj`.
   `make ios-ui FLINT_UI_DISPOSABLE=1 IOS_SIM="<name or UDID>"` runs the maintained DEBUG UI fixtures
   at Large/AX5 on an empty dedicated simulator; it cannot prove Screen Time.
   See `docs/verification/ios-ui.md` for coverage, isolation and xcresult artifacts.
   During the supervised v1 build, hold both `flint-heavy device` and
   `flint-heavy ios` slots for local UI runs; prefer hosted CI.
2. When device use is authorized and available, run `make ios-run IOS_SIM="<name or UDID>"`
   to attach the selected device to
   this worktree and install/launch Flint. Names resolve exactly; direct iOS
   commands should use exact UDIDs. The run target validates the attach identity
   before installation. Existing iOS helper replies with a missing/null backend
   still require an exact, valid UDID in fresh simulator inventory. Runs wait for
   SpringBoard after bootstatus; only FBS code 5 earns one delayed launch retry.
   An ambiguous boot timeout prints the exact possibly booted, unclaimed UDID
   for manual review and grants no shutdown rights. Use
   `make logs-ios` with the same selector for app logs.
   If `orca emulator ax` times out with `emulator_helper_failed`, run
   `orca emulator kill --device <UDID>`, then attach that exact UDID again and
   recheck `deviceUdid`. This recovers AX availability, not tap delivery.
   Before iOS input, require two fresh AX samples about one second apart showing
   Flint and an enabled target with a nonzero frame; bound readiness to eight
   polls and confirm the screenshot agrees. Tap once at the current frame center,
   then inspect a screenshot and AX for the intended destination. AX may time out
   after a successful transition; never blindly repeat a tap. Orca iOS `tap`
   can acknowledge `ok` without observable input, intermittently and depending
   on the device. Check the exact approved simulator in AGENTS.md.
   Preserve screenshot and accessibility evidence for the result.
3. Review `make gates DRY_RUN=1`, then run `make gates` for the AGENTS.md path-based
   checks against the local `origin/main` merge-base, including uncommitted work.
   Selftest selects a Python on PATH supporting fd-safe cleanup if a CLT launcher
   shadows it, and pins Apple Make launchers before fake toolchain isolation.
   `make ancestry` refreshes main and reports divergence; `make pr-status` reads
   the current branch's PR and CI state. Neither writes to the remote.
4. `orca emulator list --worktree` is not worktree-scoped. Claim devices through
   `scripts/flint-devices.sh` or the run targets above; the ledger inherits the
   same session identity as cleanup. Run targets explicitly boot cold devices;
   only a proven own boot with a matching `--incarnation` token earns `--booted`.
   Helper cleanup also requires matching PID/start-time provenance. Use
   `--created` only for a simulator you created
   using the prefix from `scripts/flint-devices.sh prefix`.
   Run `make clean-devices` before finishing, following its ownership safeguards.
   Orphan cleanup requires a saved reviewed plan plus its digest; `CONFIRM=1`
   alone never authorizes deletion, and a simulator name is only a preview hint.
   Report what changed, what actually passed, and any unavailable verification.
   Interrupted artifact removal restores the verified remaining tree without
   replacing new output. If a `.flint-clean-*` quarantine remains, review its
   printed location and `recovery.json` provenance manually; later artifact and
   orphan cleanup defers while quarantines remain.

Keep Flint local-first, account-free, and analytics-free. Treat Screen Time,
accessibility, device-owner, and anti-removal behavior as security-sensitive;
do not grant sensitive permissions or claim enforcement from build/tests alone.
Simulator evidence does not prove physical-device Screen Time behavior.


Do not send external messages, push, create/review/merge/close PRs, publish
releases, or change account/security state without explicit authorization.
Respect device reservations and task-specific limits; if Xcode, a simulator,
or hardware verification is unavailable, name the missing check honestly.
