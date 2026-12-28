#!/usr/bin/env python3
"""Check paired iPhone connectivity without logging device identifiers."""
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile


def run_readonly(args, *, cwd=None, env=None, timeout=10):
    try:
        return subprocess.run(args, cwd=cwd, env=env, text=True,
                              capture_output=True, timeout=timeout)
    except (OSError, subprocess.TimeoutExpired) as exc:
        return exc


def find_executable(command, path_value):
    if not command:
        return None
    if os.sep in command or (os.altsep and os.altsep in command):
        candidate = Path(command)
        return str(candidate) if candidate.is_file() and os.access(candidate, os.X_OK) else None
    return shutil.which(command, path=path_value)


def check_physical_iphone(env):
    """Read-only paired physical iPhone reachability via devicectl; omits personal names/IDs."""
    xcrun = find_executable("xcrun", env.get("PATH", ""))
    if not xcrun:
        return {"status": "WARN", "devices": [], "warnings": ["xcrun unavailable; physical iPhone unchecked"]}
    with tempfile.TemporaryDirectory(prefix="flint-preflight-devicectl-") as tmp:
        output = Path(tmp) / "devices.json"
        res = run_readonly([xcrun, "devicectl", "list", "devices", "--json-output", str(output)],
                           env=env, timeout=8)
        if isinstance(res, Exception) or res.returncode != 0 or not output.is_file():
            return {
                "status": "WARN",
                "devices": [],
                "warnings": ["devicectl inventory unavailable"],
            }
        try:
            payload = json.loads(output.read_text(errors="replace"))
            rows = payload.get("result", {}).get("devices", [])
            if not isinstance(rows, list):
                raise TypeError("devices must be a list")
        except (ValueError, TypeError, OSError) as exc:
            return {"status": "WARN", "devices": [], "warnings": [f"unreadable devicectl JSON: {exc}"]}

    physical = []
    for row in rows:
        if not isinstance(row, dict):
            continue
        cp = row.get("connectionProperties") or {}
        dp = row.get("deviceProperties") or {}
        hp = row.get("hardwareProperties") or {}
        if (hp.get("platform") != "iOS" or cp.get("transportType") == "sameMachine"
                or not str(hp.get("productType", "")).startswith("iPhone")):
            continue
        physical.append({
            "model": hp.get("marketingName") or hp.get("productType") or "iPhone",
            "os": dp.get("osVersionNumber") or "unknown",
            "developer_mode": dp.get("developerModeStatus") or "unknown",
            "pairing_state": cp.get("pairingState") or "unknown",
            "tunnel_state": cp.get("tunnelState") or "unknown",
            "ddi_services_available": bool(dp.get("ddiServicesAvailable")),
            "transport_type": cp.get("transportType") or "unknown",
        })

    ready = [
        d for d in physical
        if d["pairing_state"] == "paired"
        and d["developer_mode"] == "enabled"
        and d["tunnel_state"] == "connected"
        and d["ddi_services_available"]
    ]
    warnings = []
    if not physical:
        warnings.append("no paired physical iPhone reported by devicectl")
    elif not ready:
        warnings.append("paired physical iPhone is offline or missing Developer Mode / DDI services")
    return {
        "status": "OK" if ready else "WARN",
        "ready_count": len(ready),
        "devices": physical,
        "warnings": warnings,
    }


if __name__ == "__main__":
    report = check_physical_iphone(os.environ)
    print("Connected development iPhones:", report.get("ready_count", 0))
    for warning in report["warnings"]:
        print(warning)
    raise SystemExit(0 if report["status"] == "OK" else 1)
