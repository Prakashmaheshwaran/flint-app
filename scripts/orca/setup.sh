#!/bin/bash
# Offline worktree bootstrap. No Gradle/Xcode build and no device operations.
set -eu
FLINT_ENV_ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
export FLINT_ENV_ROOT
cd "$FLINT_ENV_ROOT"
. scripts/flint-env.sh

[ -d "$DEVELOPER_DIR" ] || printf '%s\n' 'WARNING: Xcode missing; iOS builds unavailable.' >&2
# Make is necessary to run the bootstrap contract. XcodeGen is needed to produce
# the generated project; fail loudly instead of claiming an incomplete setup.
command -v make >/dev/null 2>&1 || { printf '%s\n' 'ERROR: make is required for setup.' >&2; exit 1; }
if ! command -v xcodegen >/dev/null 2>&1; then
    make env
    printf '%s\n' 'ERROR: XcodeGen is required for setup (install xcodegen, then rerun).' >&2
    exit 1
fi
make ios-gen
make env
