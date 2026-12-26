#!/usr/bin/env bash
# Sourced by cleanup entry points; the bootstrap resolver owns normal tool paths.
if [[ -f "$FLINT_CLEAN_ROOT/scripts/flint-env.sh" ]]; then
  source "$FLINT_CLEAN_ROOT/scripts/flint-env.sh" || printf '%s\n' 'Cleanup: environment resolver unavailable; continuing.' >&2
fi
