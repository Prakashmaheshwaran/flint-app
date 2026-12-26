#!/bin/bash
# Source from a Flint checkout (or set FLINT_ENV_ROOT). Bash 3.2 and zsh compatible.
_flint_resolve_env() {
    local xcode_source
    if [ -n "${DEVELOPER_DIR:-}" ]; then
        xcode_source=env:DEVELOPER_DIR
        if [ "$DEVELOPER_DIR" = "${FLINT_ENV_XCODE_VALUE:-}" ]; then
            xcode_source=${FLINT_ENV_XCODE_SOURCE:-$xcode_source}
        fi
    elif [ -n "${XCODE_DEV:-}" ]; then
        DEVELOPER_DIR=$XCODE_DEV
        xcode_source=env:XCODE_DEV
    else
        # Expand in sh so a missing Xcode cannot trip zsh's NOMATCH option.
        # Same lexical latest-Xcode rule as the original Makefile, without ls.
        DEVELOPER_DIR=$(/bin/sh -c '
            selected=
            for app in /Applications/Xcode*.app; do
                [ ! -d "$app/Contents/Developer" ] || selected="$app/Contents/Developer"
            done
            printf "%s" "$selected"
        ')
        xcode_source='default:latest-/Applications/Xcode*.app'
    fi
    export DEVELOPER_DIR XCODE_DEV="$DEVELOPER_DIR"
    export FLINT_ENV_XCODE_VALUE="$DEVELOPER_DIR" FLINT_ENV_XCODE_SOURCE="$xcode_source"

}
if _flint_resolve_env; then
    unset -f _flint_resolve_env
else
    unset -f _flint_resolve_env
    return 1
fi
