#!/usr/bin/env bash
# check-release-version.sh — refuse to publish a release artifact that lies about its version.
#
#     scripts/check-release-version.sh v0.2.0        # or: make release-check TAG=v0.2.0
#
set -uo pipefail

ROOT="${ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
PROJECT_YML="$ROOT/ios-app/project.yml"
CHANGELOG="$ROOT/CHANGELOG.md"

TAG="${1:-}"
if [[ -z "$TAG" ]]; then
  echo "usage: $(basename "$0") <tag>    e.g. $(basename "$0") v0.2.0" >&2
  exit 2
fi

FAILS=0
ok()   { printf 'ok   - %s\n' "$*"; }
skip() { printf 'SKIP - %s\n' "$*"; }
bad()  { FAILS=$((FAILS + 1)); printf 'FAIL - %s\n' "$*"; }

# Take the first line of a multi-line capture. Avoids `sed ... | head -1`, whose SIGPIPE
# trips `set -o pipefail`.
_first() { printf '%s' "${1%%$'\n'*}"; }

parse_marketing_version() {
  local out; out="$(sed -n 's/^[[:space:]]*MARKETING_VERSION:[[:space:]]*"\{0,1\}\([0-9][0-9.]*\)"\{0,1\}[[:space:]]*$/\1/p')"
  _first "$out"
}

# Escape a literal version for use inside a grep basic-regex (0.1.0 -> 0\.1\.0).
_re_escape() { printf '%s' "$1" | sed 's/\./\\./g'; }

for f in "$PROJECT_YML" "$CHANGELOG"; do
  [[ -r "$f" ]] || { echo "cannot read $f (ROOT=$ROOT)" >&2; exit 2; }
done

echo "=== release version check — tag $TAG (ROOT=$ROOT) ==="

# 1. tag shape. Everything downstream is derived from it, so a bad tag is fatal now.
if [[ ! "$TAG" =~ ^v([0-9]+\.[0-9]+\.[0-9]+)(-[0-9A-Za-z.-]+)?$ ]]; then
  echo "FAIL - tag \"$TAG\" is not vX.Y.Z or vX.Y.Z-suffix (e.g. v0.2.0, v0.2.0-rc.1)" >&2
  exit 1
fi
CORE="${BASH_REMATCH[1]}"          # 0.2.0        — the semver core, no suffix
ok "tag \"$TAG\" is a semver release tag (core $CORE)"

# 3. ios MARKETING_VERSION == the semver core (CFBundleShortVersionString is digits + dots)
MKT="$(parse_marketing_version < "$PROJECT_YML")"
if [[ -z "$MKT" ]]; then
  echo "cannot parse MARKETING_VERSION from ios-app/project.yml" >&2
  exit 2
elif [[ "$MKT" == "$CORE" ]]; then
  ok "ios MARKETING_VERSION $MKT matches $CORE"
else
  bad "ios MARKETING_VERSION is $MKT but the tag says $CORE — bump MARKETING_VERSION in ios-app/project.yml."
fi

# 5. CHANGELOG section. A release with no changelog entry is a release nobody can read.
if grep -q "^## \[$(_re_escape "$CORE")\]" "$CHANGELOG"; then
  ok "CHANGELOG.md has a \"## [$CORE]\" section"
else
  bad "CHANGELOG.md has no \"## [$CORE]\" section — move the Unreleased entries under it."
fi

echo
if [[ "$FAILS" -eq 0 ]]; then
  echo "OK — $TAG is consistent with the tree. Signing and device checks remain separate."
  exit 0
fi
echo "$FAILS check(s) failed — fix them before tagging $TAG."
exit 1
