#!/bin/bash
# Device-free resolver/Make parity tests; real tool installations are not required.
# Test payloads deliberately defer expansion to child shells or keep literal data.
# shellcheck disable=SC2016
set -eu
# This limit is local to the selftest process and its children, never the caller.
# Fixtures are tiny; a runaway diagnostic must not fill the host's disk.
ulimit -c 0
ulimit -f 1024
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
WORK=$(mktemp -d "${TMPDIR:-/tmp}/flint-env-selftest.XXXXXX")
trap 'rm -rf "$WORK"' EXIT
. "$ROOT/scripts/selftest-isolation.sh"
FIXTURE="$WORK/checkout with spaces"
TEST_HOME="$WORK/home"
FAKE_BIN="$WORK/fake-bin"
mkdir -p "$FIXTURE/scripts" "$TEST_HOME" "$FAKE_BIN"
: > "$WORK/tools.log"
for tool in xcrun xcodebuild xcodegen; do
    cat > "$FAKE_BIN/$tool" <<'FAKE'
#!/bin/sh
printf '%s %s\n' "${0##*/}" "$*" >> "$FAKE_TOOL_LOG"
echo "Unexpected tool execution in env selftest: ${0##*/}" >&2
exit 90
FAKE
    chmod +x "$FAKE_BIN/$tool"
done
cp "$ROOT/scripts/flint-env.sh" "$ROOT/scripts/flint-shell.sh" "$ROOT/scripts/flint-env-report.sh" "$FIXTURE/scripts/"
cp "$ROOT/Makefile" "$FIXTURE/Makefile"
CHECKS=0
eq() {
    if [ "$2" != "$3" ]; then
        printf 'FAIL - %s\nexpected: %s\nactual: %s\n' "$1" "$2" "$3" >&2
        exit 1
    fi
    CHECKS=$((CHECKS + 1)); printf 'ok - %s\n' "$1"
}
result=$(env -i HOME="$TEST_HOME" \
    DEVELOPER_DIR='/Xcode with spaces' PATH='/usr/bin:/bin' \
    FLINT_SCRIPT="$FIXTURE/scripts/flint-env.sh" FLINT_ENV_ROOT="$FIXTURE" /bin/bash -eu -c '
        before=$PWD; before_options=$-; . "$FLINT_SCRIPT"; first=$PATH; source=$FLINT_ENV_XCODE_SOURCE
        . "$FLINT_SCRIPT"; [ "$first" = "$PATH" ]; [ "$source" = "$FLINT_ENV_XCODE_SOURCE" ]
        [ "$before" = "$PWD" ]; [ "$before_options" = "$-" ]; ! command -v _flint_resolve_env >/dev/null
        printf "%s" "$PATH"
    ')
eq 'idempotent, PATH preserved, cwd/options/functions preserved' \
    '/usr/bin:/bin' "$result"
for test_shell in /bin/bash /bin/sh /bin/zsh; do
    [ -x "$test_shell" ] || continue
    result=$(env -i HOME="$TEST_HOME" PATH="$FAKE_BIN:/usr/bin:/bin" \
        DEVELOPER_DIR=/ci/xcode \
        FLINT_SCRIPT="$FIXTURE/scripts/flint-env.sh" FLINT_ENV_ROOT="$FIXTURE" "$test_shell" -eu -c \
        '. "$FLINT_SCRIPT"; first=$PATH; . "$FLINT_SCRIPT"; [ "$first" = "$PATH" ]; printf "%s" "$DEVELOPER_DIR"')
    eq "sourceable and idempotent in $test_shell" '/ci/xcode' "$result"
done

# Use the host make explicitly: macOS ships GNU Make 3.81.
cat >> "$FIXTURE/Makefile" <<'MAKE'

env-selftest-probe:
	@printf '%s|%s\n' '$(XCODE_DEV)' "$$DEVELOPER_DIR"
env-selftest-fail:
	@exit 23
env-selftest-errexit:
	@set -e; false; printf 'unreachable\n'
MAKE
make_probe() {
    env -i HOME="$TEST_HOME" PATH="$FAKE_BIN:/usr/bin:/bin" FAKE_TOOL_LOG="$WORK/tools.log" \
        ORCA_CLI_COMMAND="$FAKE_BIN/orca" /usr/bin/make --no-print-directory -C "$FIXTURE" "$@"
}
eq 'Make aliases and recipe overrides agree, including spaces' '/override xcode|/override xcode' \
    "$(make_probe XCODE_DEV='/override xcode' env-selftest-probe)"
defaults=$(make_probe env-selftest-probe)
IFS='|' read -r make_xcode shell_xcode <<< "$defaults"
eq 'Make default XCODE_DEV alias equals resolver' "$shell_xcode" "$make_xcode"
if make_probe env-selftest-fail > "$WORK/failure.log" 2>&1; then exit 1; fi
grep -q 'Error 23' "$WORK/failure.log"
eq 'recipe exit status preserved' yes yes
if make_probe env-selftest-errexit > "$WORK/errexit.log" 2>&1; then exit 1; fi
if grep -q unreachable "$WORK/errexit.log"; then exit 1; fi
eq 'recipe errexit preserved' yes yes
make_probe XCODE_DEV=/missing/xcode help env > "$WORK/missing.log" 2>&1
grep -q 'missing' "$WORK/missing.log"
eq 'missing toolchains do not block help/env' yes yes
make_probe env > "$WORK/env.log"
make_probe doctor > "$WORK/doctor.log"
cmp "$WORK/env.log" "$WORK/doctor.log"
eq 'doctor reuses env exactly' yes yes

[ ! -s "$WORK/tools.log" ]
eq 'no build or device binary is executed by environment diagnostics' yes yes
printf '=== flint-env: %s checks passed ===\n' "$CHECKS"
