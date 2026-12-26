#!/usr/bin/env python3
"""Bounded, exact-identity boot/attach transactions for the native run scripts.

Only an explicit successful boot (iOS), or our own emulator process group
(Android), plus a verifiable incarnation can grant shutdown rights. Orca's
attach response is identity evidence, never boot or helper ownership evidence.
"""
import json
import os
from pathlib import Path
import re
import resource
import shlex
import shutil
import signal
import socket
import subprocess
import sys
import tempfile
import time
import xml.etree.ElementTree as ET

HERE = Path(__file__).resolve().parent
LEDGER = HERE.parent / "flint-devices.sh"
OUTPUT_LIMIT = 1024 * 1024
SIMCTL_QUERY_TIMEOUT = 30


class CommandTimeout(ValueError):
    """The client timed out; completion of a device operation is unknown."""


def file_limit():
    soft, hard = resource.getrlimit(resource.RLIMIT_FSIZE)
    limit = min(OUTPUT_LIMIT, hard) if hard != resource.RLIM_INFINITY else OUTPUT_LIMIT
    if soft != resource.RLIM_INFINITY:
        limit = min(limit, soft)
    resource.setrlimit(resource.RLIMIT_FSIZE, (limit, hard))


def run(args, timeout=None, check=True):
    """Bound time, output and descendants; never leave a timed-out CLI alive."""
    if timeout is None:
        # CoreSimulator queries can queue behind a peer boot. Mutating simctl
        # callers below supply explicit transaction budgets; cheap CLIs stay short.
        timeout = (SIMCTL_QUERY_TIMEOUT
                   if Path(args[0]).name == "xcrun" and args[1:2] == ["simctl"] else 3)
    with tempfile.TemporaryFile() as out, tempfile.TemporaryFile() as err:
        child = subprocess.Popen(args, stdout=out, stderr=err, start_new_session=True,
                                 preexec_fn=file_limit)
        try:
            child.wait(timeout=timeout)
        except subprocess.TimeoutExpired:
            os.killpg(child.pid, signal.SIGKILL)
            child.wait(timeout=2)
            raise CommandTimeout(f"{shlex.join(map(str, args))} timed out after {timeout:g}s")
        out.seek(0)
        err.seek(0)
        result = subprocess.CompletedProcess(args, child.returncode,
                                             out.read(OUTPUT_LIMIT).decode(errors="replace"),
                                             err.read(OUTPUT_LIMIT).decode(errors="replace"))
    if check and result.returncode:
        detail = result.stderr[-4000:].strip() or result.stdout[-4000:].strip()
        raise ValueError(f"{Path(args[0]).name} failed ({result.returncode}): {detail}")
    return result


def deadline_setting():
    value = float(os.environ.get("FLINT_AGENT_DEVICE_TIMEOUT", "60"))
    if not 0.1 <= value <= 120:
        raise ValueError("FLINT_AGENT_DEVICE_TIMEOUT must be between 0.1 and 120 seconds")
    return value


def orca(*args, timeout=3):
    result = run([os.environ.get("ORCA_CLI_COMMAND", "orca"), "emulator", *args, "--json"], timeout)
    payload = json.loads(result.stdout)
    if not isinstance(payload, dict):
        raise ValueError(f"Orca {args[0]} returned malformed JSON")
    if payload.get("ok") is False:
        raise ValueError(f"Orca {args[0]} reported failure")
    return payload["result"]


def incarnation(platform, device, avd=None, group=None):
    args = [str(LEDGER), "incarnation", platform, device]
    if avd:
        args += ["--avd", avd]
    if group is not None:
        args += ["--process-group", str(group)]
    result = run(args, timeout=5, check=False)
    token = result.stdout.strip()
    return token if result.returncode == 0 and re.fullmatch(r"v1:[0-9a-f]{64}", token) else None


def claim(platform, device, avd=None, token=None, group=None, helper_pid=None):
    args = [str(LEDGER), "claim", platform, device]
    if avd:
        args += ["--avd", avd]
    if token:
        args += ["--booted", "--incarnation", token]
        if group is not None:
            args += ["--process-group", str(group)]
    if helper_pid is not None:
        args += ["--helper-pid", str(helper_pid)]
    result = run(args, timeout=8)
    print(result.stdout.strip(), file=sys.stderr)


def attach(platform, device, timeout):
    result = orca("attach", device, "--worktree", f"path:{Path.cwd()}", timeout=timeout)
    if not isinstance(result, dict):
        raise ValueError("Orca attach returned malformed identity; no claim/install/launch")
    info = result.get("info")
    if not isinstance(info, dict):
        raise ValueError("Orca attach returned malformed identity; no claim/install/launch")
    actual = info.get("deviceUdid")
    backend = info.get("backend")
    # Reused iOS helpers can omit backend (or return null). Accept only that
    # variant, with an exact UUID independently present in fresh simctl data.
    reused_ios = platform == "ios" and backend is None
    if (result.get("attached") is not True or actual != device
            or (backend != platform and not reused_ios)):
        raise ValueError(
            f"Orca attach identity mismatch: expected {platform} {device!r}, "
            f"returned {info.get('backend')!r} {actual!r}. No claim/install/launch. "
            "Returned device/helper is preserved; scoped helper recovery requires review."
        )
    if platform == "ios":
        if not isinstance(actual, str) or not re.fullmatch(
                r"[A-Fa-f0-9]{8}(?:-[A-Fa-f0-9]{4}){3}-[A-Fa-f0-9]{12}", actual):
            raise ValueError("Orca attach returned an invalid simulator UDID; no claim/install/launch")
    if reused_ios:
        if ios_state(actual) != "Booted":
            raise ValueError(f"Simulator {actual} is not booted; no claim/install/launch")
    helper_pid = info.get("helperPid")
    if helper_pid is not None and (type(helper_pid) is not int or helper_pid <= 1):
        raise ValueError("Orca attach returned an invalid helper PID; no claim/install/launch")
    # The ledger independently verifies this PID, device and process start time.
    return helper_pid


def ios_state(device):
    payload = json.loads(run(["xcrun", "simctl", "list", "devices", "available", "--json"]).stdout)
    runtimes = payload.get("devices") if isinstance(payload, dict) else None
    if not isinstance(runtimes, dict) or any(
            not isinstance(devices, list) or any(not isinstance(d, dict) for d in devices)
            for devices in runtimes.values()):
        raise ValueError("simctl returned malformed simulator inventory; no claim/install/launch")
    matches = [d for devices in runtimes.values() for d in devices
               if d.get("udid") == device and d.get("isAvailable", True)]
    if len(matches) != 1 or matches[0].get("state") not in ("Shutdown", "Booted"):
        raise ValueError(f"Simulator {device} is unavailable or not in a settled state")
    return matches[0]["state"]


def rollback(platform, device, token, avd=None, group=None):
    if not token or incarnation(platform, device, avd, group) != token:
        print(f"Preserved {platform} {device}: no matching boot ownership proof for rollback.", file=sys.stderr)
        return
    # Rollback shares cleanup's claim lock and peer checks. A matching boot
    # token alone cannot authorize powering off a device another worker uses.
    args = [str(LEDGER), "rollback", platform, device, "--incarnation", token]
    if avd:
        args += ["--avd", avd]
    if group is not None:
        args += ["--process-group", str(group)]
    run(args, timeout=10)
    print(f"Rolled back only our verified {platform} boot: {device}; Orca helpers were not killed.", file=sys.stderr)


def springboard_ready(device, timeout):
    # bootstatus can finish before the system shell is running. This is a
    # bounded readiness check, not a diagnosis of the observed FBS code 5.
    wait = min(timeout, SIMCTL_QUERY_TIMEOUT)
    deadline = time.monotonic() + wait
    query = ["xcrun", "simctl", "spawn", device, "launchctl", "print", "system/com.apple.SpringBoard"]
    while (remaining := deadline - time.monotonic()) > 0:
        try:
            result = run(query, timeout=min(SIMCTL_QUERY_TIMEOUT, remaining), check=False)
            pid = re.search(r"^\s*pid\s*=\s*([0-9]+)\s*$", result.stdout, re.MULTILINE)
            if (result.returncode == 0 and pid and int(pid[1]) > 1
                    and re.search(r"^\s*state\s*=\s*running\s*$", result.stdout, re.MULTILINE)):
                return
        except CommandTimeout:
            pass
        time.sleep(min(0.2, max(0, deadline - time.monotonic())))
    raise ValueError(f"Simulator {device} SpringBoard readiness timed out after {wait:g}s; "
                     f"query: {shlex.join(query)}; stopping before any further app launch")


def ios_launch(device, bundle):
    timeout = deadline_setting()
    for attempt in range(2):
        result = run(["xcrun", "simctl", "launch", device, bundle], timeout=timeout, check=False)
        print(result.stdout, end="")
        print(result.stderr, end="", file=sys.stderr)
        if result.returncode == 0:
            return
        fbs_code5 = re.search(r"\bdomain\s*=\s*FBSOpenApplicationServiceErrorDomain,\s*code\s*=\s*5\b",
                              result.stderr + result.stdout)
        if attempt:
            raise ValueError(f"simctl launch still failed after one retry for {device} "
                             f"(exit {result.returncode}); no further retry")
        if not fbs_code5:
            raise ValueError(f"simctl launch failed for {device} (exit {result.returncode}); no further retry")
        print("FBS code 5: retrying launch once after a short delay; root cause remains unproven.", file=sys.stderr)
        time.sleep(0.5)
        springboard_ready(device, timeout)


def ios(device):
    timeout = deadline_setting()
    token = None
    own_boot = False
    try:
        # This observation is deliberately after xcodebuild, not before it.
        if ios_state(device) == "Shutdown":
            try:
                boot = run(["xcrun", "simctl", "boot", device], timeout=10, check=False)
            except CommandTimeout:
                print(f"Warning: simulator {device} is possibly booted, unclaimed; review manually. "
                      "The timed-out boot grants no shutdown rights.", file=sys.stderr)
                raise
            if boot.returncode == 0:
                own_boot = True
                token = incarnation("ios", device)
            elif ios_state(device) != "Booted":
                raise ValueError(f"Could not boot simulator {device}: {boot.stderr[-2000:].strip()}")
            # Another actor won a failed boot: use it, but acquire no shutdown rights.
        run(["xcrun", "simctl", "bootstatus", device, "-b"], timeout=timeout)
        springboard_ready(device, timeout)
        if token and incarnation("ios", device) != token:
            token = None
        helper_pid = attach("ios", device, timeout)
        claim("ios", device, token=token, helper_pid=helper_pid)
        if own_boot and not token:
            print("Boot incarnation unavailable or changed; claimed use only, without shutdown rights.", file=sys.stderr)
    except (ValueError, OSError, KeyError, TypeError) as exc:
        if own_boot:
            try:
                rollback("ios", device, token)
            except (ValueError, OSError) as rollback_error:
                print(f"Rollback deferred: {rollback_error}", file=sys.stderr)
        raise exc


def main():
    try:
        if sys.argv[1] == "ios":
            ios(sys.argv[2])
        elif sys.argv[1] == "ios-launch":
            ios_launch(sys.argv[2], sys.argv[3])
        else:
            raise ValueError("Unknown device-run operation")
    except (ValueError, OSError, KeyError, TypeError) as exc:
        print(f"Device run stopped: {exc}", file=sys.stderr)
        return 2
    return 0


if __name__ == "__main__":
    sys.exit(main())
