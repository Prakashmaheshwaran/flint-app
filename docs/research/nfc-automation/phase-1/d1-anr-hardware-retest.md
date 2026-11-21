# D-1 — startup ANR: hardware retest procedure

Purpose: decide whether the ANR seen on the emulator is an **app defect** or an artefact of a
software-rendered, CPU-starved guest. **Do not change code until this procedure produces a verdict.**

## What was observed (emulator, 2026-11-17)

```
E ActivityManager: ANR in com.flint.peakfocus (com.flint.peakfocus/.MainActivity)
E ActivityManager: Reason: Input dispatching timed out (… MainActivity is not responding.
                    Waited 5001ms for FocusEvent(hasFocus=true)).
E ActivityManager: Load: 11.42 / 15.82 / 11.43
```

- Three ANR records exist in `dropbox` for the package (two with `hasFocus=true`, one `false`).
- Cold starts measured **13.5 s** and **17.4 s** (`am start -W` → `Status: timeout`, WaitTime 17 352 ms).
- Guest ran `swiftshader_indirect` (software GPU), 2 GB RAM, while a Gradle `--rerun-tasks` build
  saturated the host.
- On retry with the host idle: **no ANR**, app at **0.0 % CPU** idle, **114 MB PSS**.

Working hypothesis: an input event arriving while the first frame is still being produced under
severe CPU starvation. Not yet proven either way.

## What "fixed" would look like

The ANR is `Input dispatching timed out` on a **FocusEvent**, not a `BroadcastReceiver` or service
timeout. That pattern is consistent with a slow first frame + an early tap. A real defect would show
the main thread blocked in app code — which the hardware traces below will reveal.

## Procedure (physical phone, release build)

### Setup
1. Install the **release** APK (same artefact as the emulator run).
2. Disable battery optimisation for Flint (so the test measures the app, not throttling).
3. Keep the phone cool and above 50 % battery.
4. Enable **Developer options → ANR show background ANRs** and keep `adb` available if possible.

### R-1 — cold start timing, 5 runs
For each run: force-stop, then launch from the launcher icon, and time until the Today screen is
interactive (a human with a stopwatch is acceptable; `adb shell am start -W` is better).

Record: `TotalTime`, `WaitTime`, and whether the UI was interactive before the number.

| Run | Cold start | Notes |
|---|---|---|
| 1 | | |
| 2 | | |
| 3 | | |
| 4 | | |
| 5 | | |

**Pass:** every run under ~3 s on a mid-range device, or under ~5 s on a low-end device, with no
`Status: timeout`.

### R-2 — tap during startup (the actual ANR trigger)
Force-stop, launch, and **tap the screen immediately** (within the first second), 10 times.
Record whether the ANR dialog appears and, if it does, the exact message.

**Pass:** 0 ANRs in 10 attempts.
**Fail:** any ANR → capture and go to R-3.

### R-3 — if it reproduces, capture the stack
```sh
adb shell dumpsys dropbox --print data_app_anr > anr-$(date +%s).txt
adb shell cat /data/anr/traces.txt > traces-$(date +%s).txt   # needs root or a debuggable build
adb logcat -d -b events | grep -i am_anr
```
Look for the **main thread** state in the trace:
- `Native`/`Runnable` inside Compose/measure/layout → rendering, likely device-class issue.
- `Blocked` on a lock, DataStore read, or file I/O in `MainActivity`/`FlintApplication` → **app defect**.
- `Waiting` on a coroutine with no progress → possible deadlock.

### R-4 — steady state
With the app open and idle for 5 minutes: CPU should be ~0 %, and there must be no wakelock growth.

```sh
adb shell top -n 1 -b | grep flint
adb shell dumpsys batterystats --charged com.flint.peakfocus | head -40
```

**Pass:** ≤ 1 % CPU idle, no wakelock held by the app.

## Verdict rules

| Result | Conclusion |
|---|---|
| R-1 all under threshold, R-2 zero ANRs | **Emulator artefact.** Record it, close D-1, no code change. |
| R-1 slow **and** R-2 reproduces with the main thread in app code | **Genuine defect.** Capture R-3 output, open a finding with the trace, and get authorisation **before** touching `MainActivity` or the NFC composition root. |
| R-1 slow, R-2 reproduces, main thread in rendering | Device-class limitation. Report start-up cost honestly; consider a follow-up task, not a freeze change. |

## What this procedure does *not* cover

- It does not test NFC. It is about startup responsiveness only.
- It must not be used to justify a speculative fix. A change requires the R-3 evidence and explicit
  authorisation, because the implementation is frozen.
