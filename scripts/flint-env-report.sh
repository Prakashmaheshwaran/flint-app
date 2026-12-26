#!/bin/bash
set -eu
FLINT_ENV_ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
. "$FLINT_ENV_ROOT/scripts/flint-env.sh"

printf '%s\n' '== Flint toolchain (source; path exists) =='
for name in DEVELOPER_DIR XCODE_DEV; do
    case "$name" in
        *) value=$DEVELOPER_DIR; origin=$FLINT_ENV_XCODE_SOURCE ;;
    esac
    present=missing
    [ ! -d "$value" ] || present=exists
    printf '%-17s %s [%s; %s]\n' "$name" "${value:-<unset>}" "$origin" "$present"
done
printf '%-17s %s\n' PATH "$PATH"
for tool in xcodebuild xcodegen; do
    location=$(command -v "$tool" 2>/dev/null) || location='MISSING (not on PATH)'
    printf '%-17s %s\n' "$tool" "$location"
done
