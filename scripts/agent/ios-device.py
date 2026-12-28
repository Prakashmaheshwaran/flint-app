#!/usr/bin/env python3
"""Resolve one available simulator name/UDID from simctl JSON; never select 'booted'."""
import argparse
import json
import re
import sys

UUID_RE = re.compile(r"^[A-Fa-f0-9]{8}(?:-[A-Fa-f0-9]{4}){3}-[A-Fa-f0-9]{12}$")


def runtime_label(identifier):
    prefix = "com.apple.CoreSimulator.SimRuntime."
    raw = identifier[len(prefix):] if identifier.startswith(prefix) else identifier
    match = re.fullmatch(r"([A-Za-z]+)-([0-9]+)-([0-9]+)(?:-(.+))?", raw)
    if not match:
        return identifier
    platform, major, minor, suffix = match.groups()
    base = f"{platform} {major}.{minor}"
    return f"{base} ({suffix})" if suffix else base


def runtime_matches(identifier, expected):
    if not expected:
        return True
    return expected in (identifier, runtime_label(identifier))


def format_candidates(entries):
    if not entries:
        return ""
    lines = ["Available simulators:"]
    for runtime_key, device in entries[:12]:
        lines.append(
            f"  - {device.get('name', '?')} | {runtime_label(runtime_key)} | "
            f"{device.get('udid', '?')} ({device.get('state', 'unknown')})"
        )
    return "\n" + "\n".join(lines)


def main(argv=None):
    parser = argparse.ArgumentParser(description="Resolve one available iOS simulator.")
    parser.add_argument("selector", help="Exact simulator UDID or unique simulator name")
    parser.add_argument("--state", action="store_true", help="Print UDID and state")
    parser.add_argument("--details", action="store_true", help="Print UDID, state, name, and runtime")
    parser.add_argument("--require-udid", action="store_true", help="Reject bare simulator names")
    parser.add_argument("--require-idle", action="store_true", help="Reject active or transitioning iOS simulators")
    parser.add_argument("--runtime", default="", help="Require matching runtime label or identifier")
    args = parser.parse_args(argv)

    selector = args.selector
    payload = json.load(sys.stdin)
    runtimes = payload.get("devices") if isinstance(payload, dict) else None
    if not isinstance(runtimes, dict):
        print("simctl returned malformed simulator inventory; set IOS_SIM to a unique simulator UDID.", file=sys.stderr)
        return 2

    all_available = [
        (runtime_key, device)
        for runtime_key, rows in runtimes.items()
        if isinstance(rows, list)
        for device in rows
        if isinstance(device, dict) and device.get("isAvailable", True)
    ]

    if args.require_idle and any(
        runtime_label(runtime).startswith("iOS ") and device.get("state") != "Shutdown"
        for runtime, device in all_available
    ):
        print("An iOS simulator is active or transitioning. Leave it untouched and retry later.", file=sys.stderr)
        return 2

    if not selector or selector.strip().lower() == "booted":
        print(
            f"IOS_SIM={selector!r} is not allowed; set IOS_SIM to a unique simulator UDID "
            "(see xcrun simctl list devices available)." + format_candidates(all_available),
            file=sys.stderr,
        )
        return 2

    if args.require_udid and not UUID_RE.fullmatch(selector):
        name_matches = [
            (runtime_key, device)
            for runtime_key, device in all_available
            if device.get("name") == selector and runtime_matches(runtime_key, args.runtime)
        ]
        hint_entries = name_matches or all_available
        print(
            f"IOS_SIM={selector!r} is not an explicit simulator UDID; set IOS_SIM to a unique simulator UDID "
            "(see xcrun simctl list devices available)." + format_candidates(hint_entries),
            file=sys.stderr,
        )
        return 2

    matches = [
        (runtime_key, device)
        for runtime_key, device in all_available
        if runtime_matches(runtime_key, args.runtime)
        and (
            (UUID_RE.fullmatch(selector) and str(device.get("udid", "")).lower() == selector.lower())
            or (not args.require_udid and selector in (device.get("name"), device.get("udid")))
        )
    ]
    if len(matches) != 1:
        runtime_note = f" on runtime {args.runtime!r}" if args.runtime else ""
        hint_entries = matches or [
            (runtime_key, device)
            for runtime_key, device in all_available
            if selector in (device.get("name"), device.get("udid"))
        ] or all_available
        print(
            f"IOS_SIM={selector!r}{runtime_note} matches {len(matches)} available simulators; "
            "set IOS_SIM to a unique simulator UDID "
            "(see xcrun simctl list devices available)." + format_candidates(hint_entries),
            file=sys.stderr,
        )
        return 2

    runtime_key, device = matches[0]
    if args.details:
        print(f'{device["udid"]}\t{device.get("state", "unknown")}\t{device.get("name", "")}\t{runtime_label(runtime_key)}')
    elif args.state:
        print(f'{device["udid"]}\t{device.get("state", "unknown")}')
    else:
        print(device["udid"])
    return 0


if __name__ == "__main__":
    sys.exit(main())
