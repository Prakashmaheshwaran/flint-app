# Flint contribution rules

## Repository
- Flint is a native iPhone app.
- Never hand-edit `ios-app/Flint.xcodeproj`; edit `project.yml` and run `make ios-gen`.
- Preserve existing user changes and inspect the PR/branch graph before consolidation.

## Workspace
- `scripts/flint-env.sh` resolves tool paths for Make/setup; source it for direct shell commands. Existing Xcode environment wins.
- Run `make env` (or `make doctor`) for paths, sources, and missing tools. Use a separate Git checkout for each independent task. Keep the base revision and all uncommitted files together.
- Coordinate local work in OpenBot. Follow the device rules for this Mac below. Do not send raw UI input through simctl.
- If `orca emulator ax` times out with `emulator_helper_failed`, recover the authorized helper using `orca emulator kill --device <UDID>`, then attach that exact UDID again and verify the returned `deviceUdid`.
- Run targets validate exact returned device identity. An existing iOS helper may omit its backend only when its exact, valid UDID is independently verified in the simulator inventory. iOS names resolve exactly to a UDID; prefer exact UDIDs for direct Orca commands.
- iOS runs wait for SpringBoard after bootstatus and retry launch once only for FBS code 5. A timed-out boot grants no shutdown rights; review the exact UDID in the "possibly booted, unclaimed" warning manually.
- Before iOS input, require two fresh AX samples about one second apart showing Flint and an enabled target with a nonzero frame, plus an agreeing screenshot (bound readiness to eight polls). Tap once, then verify pixels and AX; a transition-time AX timeout is not a failed tap. Helper restart recovers AX availability only; never repeat taps blindly.
- Orca iOS `tap` can return `ok` without observable input; prefer iPhone 17 for UI verification. The latest iPhone 17e failure persisted with a fresh helper, and boot origin does not explain it. Device Hub running is a suspected cause per [Orca #23997](https://github.com/stablyai/orca/issues/23997), unconfirmed because the simulator flag was not captured. Verify every postcondition with screenshot + AX, never repeat taps blindly, and report unresolved failures using the [upstream investigation](https://github.com/stablyai/orca/issues/23997#issuecomment-6461183992).

## Verification
- iOS changes: run `make verify-ios` when the toolchain is available.
- `scripts/` or `Makefile` changes: run `make selftest`.
- Selftest deadlines stop registered command trees before fixture removal; Apple Make launchers are pinned to native gnumake before fake toolchain isolation. If CLT-first PATH selects older Python, selftest selects a compatible python3 on PATH without weakening fd-safe cleanup.
- Report unavailable simulator, Xcode, or physical-device verification honestly.

## Agent commands

Start with `make help` and the project `flint-dev` skill (`.agents/skills/flint-dev`).

| Target | When to use |
| --- | --- |
| `make env` | Inspect the resolved local build environment. |
| `make gates DRY_RUN=1` / `make gates` | Plan/run the gates for changed paths vs the local `origin/main` merge-base, including uncommitted work. |
| `make verify-ios` | Check legal resources, build the app and extensions, and run unit tests on the approved iPhone 17 simulator. |
| `make ios-ui FLINT_UI_DISPOSABLE=1 IOS_SIM="<name or UDID>"` | Only on an empty, dedicated simulator with the required controls. Never use on a shared simulator. |
| `make logs-ios` | Inspect Flint logs using the same `IOS_SIM` selector as the run command. |
| `make pr-status` | Read the current branch's PR, checks and recent CI runs. |
| `make ancestry` | Fetch main and inspect ahead/behind counts and ancestry without remote writes. |
| `make clean-devices` | Release worktree-owned device resources before finishing. |

For UI coverage and xcresult provenance, see `docs/verification/ios-ui.md`. During
the supervised v1 build, local UI runs require both `flint-heavy device` and
`flint-heavy ios` slots; prefer the hosted `iOS UI fixtures` workflow.

## GitHub
- PR creation, review submission, merge, close, admin bypass, branch deletion, and release publication are external actions requiring explicit authorization.
- Verify CI and branch ancestry before merging.
- Never use admin bypass merely to avoid a failing or missing check.

## Product
- Preserve Flint’s local-first, no-account, no-analytics product posture.
- Treat Screen Time, accessibility, device-owner, and anti-removal behavior as security-sensitive.

## Cleanup
- Claim devices used by this worktree with `scripts/flint-devices.sh claim`; `--booted` requires proof this invocation booted it and a matching `--incarnation` token. Run targets manage this proof. Use `--created` only for a simulator you created with the prefix from `scripts/flint-devices.sh prefix`,. Stale or unverifiable incarnations never authorize shutdown.
- `orca emulator list --worktree` is not worktree-scoped ([Orca #34749](https://github.com/stablyai/orca/issues/34749)). Use the claim ledger (or `make ios-run`), which inherits the session identity used by cleanup; list output is not ownership evidence.
- Run `make clean-devices` before `worker_done` or ending an agent session; unclaimed/shared devices are preserved. Project `SessionEnd` hooks provide best-effort cleanup when enabled/trusted; they do not run after every turn.
- Keep build outputs while a human may continue work. `make clean` removes worktree artifacts; the Orca archive hook releases devices and artifacts before removal. Cleanup rejects noncanonical paths and symlink ancestors. `make clean-orphans ORPHAN_PLAN=plan.json` previews; deletion requires the reviewed plan and its digest (`CONFIRM=1 ORPHAN_PLAN=plan.json ORPHAN_DIGEST=...`). Names alone never authorize simulator deletion; legacy exceptions require explicitly reviewed exact UDIDs in the plan.
- Interrupted artifact deletion restores the verified remaining directory without replacing a new build. If restoration is unsafe, cleanup prints the retained `.flint-clean-*` directory and its `recovery.json` provenance; later artifact/orphan cleanup defers for manual review while a quarantine remains.

## Local resource guardrails (this Mac)

These rules take precedence over the Orca instructions above.

- Use Git, XcodeGen and Xcode directly. Run `make verify-ios` for the local iOS gate. Orca is unavailable here, so neither `make ios-run` nor the local `make ios-ui` workflow is available. Never set CI flags to bypass local device checks.
- Xcode is project-scoped here: open it only for Flint work and quit it as soon as the build or simulator session ends. Never leave it running between tasks.
- `DeviceHub.app` and `Simulator.app` are separate processes from Xcode. Quit both when the run/finish step completes; quitting Xcode closes neither.
- One iOS target only: runtime **iOS 27.2**, device **`iPhone 17`** with the exact UDID pinned locally using `git config --local flint.iosSimulatorUDID <approved-UDID>`. Do not boot `iPhone Air`, `iPhone 17e`, or any iPad simulator, and do not install another iOS runtime.
- At most one iOS simulator may be booted at a time.
- Check live simulator inventory before and after testing. Stop if the approved simulator is busy, has restarted or has an unexpected identity. Do not rely on an external cleanup service.
- Run `make clean-devices` and confirm shutdown at the end. Only release resources this run owns, following the Cleanup rules above. Preserve shared devices and user data. Real iPhone installs and tests need owner authorization.
- OrbStack is not part of the build or test path: `orb start` before container work and `orb stop` immediately after.
